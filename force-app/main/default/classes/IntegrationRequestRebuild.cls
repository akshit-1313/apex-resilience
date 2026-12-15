/**
 * @description The Flow action behind the Rebuild & Replay button: rebuilds requests' payloads from
 * their source records, then replays them (IntegrationRequestReplay.rebuildAndReplay). It's a class
 * of its own because an Apex class can declare only one @InvocableMethod, and Replay has it.
 *
 * It returns a message for each request instead of throwing: an exception would roll back the
 * requests that could be rebuilt, just to report the ones that couldn't.
 */
public inherited sharing class IntegrationRequestRebuild {
  @TestVisible
  private static final String REBUILT = 'Rebuilt from the source record and queued to send again.';
  @TestVisible
  private static final String NO_REQUEST = 'Skipped: no request was given.';

  /**
   * @description Rebuilds and replays requests from Flow.
   * @param requestIds the requests' Ids
   * @return one result per request, in the same order: what happened to it
   */
  @InvocableMethod(
    label='Rebuild and Replay Integration Requests'
    description='Rebuilds the payloads of Needs Attention and Dead-lettered integration requests from their source records, then sends them again.'
    category='apex-resilience'
  )
  public static List<Result> rebuildFromFlow(List<Id> requestIds) {
    Set<Id> ids = new Set<Id>(requestIds);
    ids.remove(null);
    Map<Id, String> skipped = ids.isEmpty()
      ? new Map<Id, String>()
      : IntegrationRequestReplay.rebuildAndReplay(ids);
    List<Result> results = new List<Result>();
    for (Id requestId : requestIds) {
      Result result = new Result();
      if (requestId == null) {
        result.message = NO_REQUEST;
      } else {
        result.message = skipped.containsKey(requestId)
          ? skipped.get(requestId)
          : REBUILT;
      }
      results.add(result);
    }
    return results;
  }

  /**
   * @description What happened to one request.
   */
  public class Result {
    /** @description Rebuilt and queued, or why the request was skipped. */
    @InvocableVariable(
      label='Message'
      description='Rebuilt and queued, or why the request was skipped.'
    )
    public String message;
  }
}
