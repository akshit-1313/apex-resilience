/**
 * @description Optional second interface for a request's handler: rebuilds payloads from the
 * Salesforce records they were made from. After someone fixes the data on the source record, Rebuild
 * & replay (IntegrationRequestReplay.rebuildAndReplay) sends a fresh payload instead of the one
 * that failed, with no hand-editing. Automatic retries never call it: a retry resends the same
 * message.
 *
 * Contract:
 * - Bulk: one call per handler class, with the SourceRecordId__c of every request being rebuilt.
 * - Return a map from source record Id to the new payload. Leave out a record that no longer exists
 *   or can't become a payload: its request is skipped and reported, never sent with its old payload.
 * - It runs as the person who clicked Rebuild & replay. Declare the class with sharing, and query
 *   WITH USER_MODE, if that person's record and field access should apply.
 * - Don't call out: the caller may already have done DML in the same transaction.
 */
public interface IntegrationPayloadBuilder {
  /**
   * @description Builds a payload for each source record.
   * @param sourceRecordIds the requests' source records
   * @return the new payload for each source record that can have one
   */
  Map<Id, String> buildPayloads(Set<Id> sourceRecordIds);
}
