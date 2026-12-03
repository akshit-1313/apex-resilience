/**
 * @description Partial DML for batch jobs, with row-lock retries through the request ledger.
 *
 * insertRecords() and updateRecords() run Database.insert/update(records, false) as the calling
 * user, classify each failed row, and submit only the RETRYABLE ones (row locks: UNABLE_TO_LOCK_ROW,
 * including a lock hit inside a trigger) to IntegrationRequest__c. Each becomes one request whose
 * handler re-applies that record later, with backoff, so a batch no longer drops records on lock
 * contention. Every other failure is returned to the caller, which knows what to do with bad data.
 *
 * Each queued row is stored as JSON in Payload__c, so it must fit in 131,072 characters; a row that
 * doesn't is returned unqueued. A record is re-applied as it was when it failed: if something else
 * changes it in the meantime, the retry overwrites the fields it carries.
 */
public inherited sharing class IntegrationDmlRetry {
  // Payload__c's length. Test-visible: no standard object's row is reliably that big in a test.
  @TestVisible
  private static Integer maxPayloadLength = 131072;
  private static final String HANDLER = 'IntegrationDmlRetry.RetryHandler';

  // Tests can't produce a real row lock, so they classify a reproducible error as RETRYABLE here.
  @TestVisible
  private static FailureClassifier classifierForTest;

  /** @description What happened to one record. */
  public class RowOutcome {
    /** @description The record, with its Id if it was inserted. */
    public SObject record;
    /** @description Whether the DML succeeded. */
    public Boolean success;
    /** @description The failed row's verdict; null when it succeeded. */
    public FailureClass verdict;
    /** @description The ledger request that will retry the row; null unless it was queued. */
    public Id retryRequestId;
    /** @description The row's DML errors; empty when it succeeded. */
    public List<Database.Error> errors;
  }

  /** @description What the retry handler stores for one row. */
  public class Payload {
    /** @description insert or update. */
    public String operation;
    /** @description The record's SObject type, such as Account. */
    public String sobjectType;
    /** @description The record as JSON. */
    public String record;
  }

  /**
   * @description Inserts records, queueing rows that failed on a row lock for retry.
   * @param integration the integration name the retries are recorded under
   * @param records the records
   * @return one outcome per record, in order
   */
  public static List<RowOutcome> insertRecords(
    String integration,
    List<SObject> records
  ) {
    return applyAndQueue(
      integration,
      'insert',
      records,
      Database.insert(records, false)
    );
  }

  /**
   * @description Updates records, queueing rows that failed on a row lock for retry.
   * @param integration the integration name the retries are recorded under
   * @param records the records
   * @return one outcome per record, in order
   */
  public static List<RowOutcome> updateRecords(
    String integration,
    List<SObject> records
  ) {
    return applyAndQueue(
      integration,
      'update',
      records,
      Database.update(records, false)
    );
  }

  private static List<RowOutcome> applyAndQueue(
    String integration,
    String operation,
    List<SObject> records,
    List<Database.SaveResult> results
  ) {
    FailureClassifier classifier = classifierForTest != null
      ? classifierForTest
      : new ConfiguredFailureClassifier();
    List<RowOutcome> outcomes = new List<RowOutcome>();
    List<IntegrationRequest__c> retries = new List<IntegrationRequest__c>();
    List<RowOutcome> queued = new List<RowOutcome>();
    for (Integer i = 0; i < records.size(); i++) {
      RowOutcome outcome = new RowOutcome();
      outcome.record = records[i];
      outcome.success = results[i].isSuccess();
      outcome.errors = results[i].getErrors();
      if (!outcome.success) {
        outcome.verdict = classifier.classify(
          IntegrationFailure.fromDmlErrors(integration, outcome.errors)
        );
        IntegrationRequest__c retry = retryFor(
          integration,
          operation,
          records[i]
        );
        if (outcome.verdict == FailureClass.RETRYABLE && retry != null) {
          retries.add(retry);
          queued.add(outcome);
        }
      }
      outcomes.add(outcome);
    }
    if (!retries.isEmpty()) {
      List<Id> requestIds = IntegrationRequests.submit(retries);
      for (Integer i = 0; i < queued.size(); i++) {
        queued[i].retryRequestId = requestIds[i];
      }
    }
    return outcomes;
  }

  private static IntegrationRequest__c retryFor(
    String integration,
    String operation,
    SObject record
  ) {
    Payload payload = new Payload();
    payload.operation = operation;
    payload.sobjectType = String.valueOf(record.getSObjectType());
    payload.record = JSON.serialize(record);
    String serialized = JSON.serialize(payload);
    if (serialized.length() > maxPayloadLength) {
      return null;
    }
    return new IntegrationRequest__c(
      Integration__c = integration,
      Handler__c = HANDLER,
      Payload__c = serialized
    );
  }

  /**
   * @description Re-applies one queued row: the handler behind every request this class submits.
   */
  public class RetryHandler implements IntegrationRequestHandler {
    /**
     * @description Inserts or updates the stored record again.
     * @param request the request, whose Payload__c is a Payload
     * @return null on success; otherwise the row's DML errors
     */
    public IntegrationFailure handle(IntegrationRequest__c request) {
      Payload payload = (Payload) JSON.deserialize(
        request.Payload__c,
        Payload.class
      );
      SObject record = (SObject) JSON.deserialize(
        payload.record,
        Type.forName(payload.sobjectType)
      );
      Database.SaveResult result = payload.operation == 'insert'
        ? Database.insert(record, false)
        : Database.update(record, false);
      return result.isSuccess()
        ? null
        : IntegrationFailure.fromDmlErrors(
            request.Integration__c,
            result.getErrors()
          );
    }
  }
}
