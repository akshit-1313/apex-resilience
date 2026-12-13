/**
 * @description Deletes Succeeded requests older than a retention period, so the ledger doesn't
 * grow without limit. Failed requests (NeedsAttention, DeadLettered) are never purged
 * automatically: they are the evidence a person needs to fix and replay them.
 *
 * Deleted requests are also emptied from the Recycle Bin, so a busy integration doesn't fill it.
 *
 * Without sharing: it runs as whoever scheduled it, and must purge every user's requests
 * (IntegrationRequest__c is Private, and system mode doesn't bypass sharing).
 *
 * Schedule it with IntegrationRequestPurge.schedule(): daily at 02:00, keeping 30 days.
 */
public without sharing class IntegrationRequestPurge implements Database.Batchable<SObject>, Schedulable {
  /** @description Name of the scheduled job created by schedule(). */
  public static final String JOB_NAME = 'apex-resilience purge';
  /** @description Days a Succeeded request is kept when no retention is given. */
  public static final Integer DEFAULT_RETENTION_DAYS = 30;

  private final Integer retentionDays;

  /**
   * @description Creates a purge that keeps Succeeded requests for 30 days.
   */
  public IntegrationRequestPurge() {
    this(DEFAULT_RETENTION_DAYS);
  }

  /**
   * @description Creates a purge with a custom retention period.
   * @param retentionDays days to keep a Succeeded request after it completed, at least 1
   * @throws IllegalArgumentException if retentionDays is null or less than 1
   */
  public IntegrationRequestPurge(Integer retentionDays) {
    if (retentionDays == null || retentionDays < 1) {
      throw new IllegalArgumentException(
        'Retention must be at least 1 day, got ' + retentionDays + '.'
      );
    }
    this.retentionDays = retentionDays;
  }

  /**
   * @description Selects Succeeded requests that completed before the retention period.
   * @param context the batch context
   * @return the requests to delete
   */
  public Database.QueryLocator start(Database.BatchableContext context) {
    Datetime cutoff = System.now().addDays(-retentionDays);
    return Database.getQueryLocator(
      [
        SELECT Id
        FROM IntegrationRequest__c
        WHERE
          Status__c = :IntegrationDispatcher.SUCCEEDED
          AND CompletedAt__c < :cutoff
        WITH SYSTEM_MODE
      ]
    );
  }

  /**
   * @description Deletes one scope of requests and empties them from the Recycle Bin.
   * @param context the batch context
   * @param scope the requests
   */
  public void execute(
    Database.BatchableContext context,
    List<IntegrationRequest__c> scope
  ) {
    Database.delete(scope, false, AccessLevel.SYSTEM_MODE);
    Database.emptyRecycleBin(scope);
  }

  /**
   * @description Nothing to do after the last scope.
   * @param context the batch context
   */
  public void finish(Database.BatchableContext context) {
    // Deletion is complete; there's nothing to summarise.
    return;
  }

  /**
   * @description Runs the purge when the schedule fires.
   * @param context the schedule context
   */
  public void execute(SchedulableContext context) {
    Database.executeBatch(new IntegrationRequestPurge(retentionDays));
  }

  /**
   * @description Schedules the purge daily at 02:00, keeping 30 days.
   * @return the CronTrigger Id
   */
  public static Id schedule() {
    return System.schedule(
      JOB_NAME,
      '0 0 2 * * ?',
      new IntegrationRequestPurge()
    );
  }
}
