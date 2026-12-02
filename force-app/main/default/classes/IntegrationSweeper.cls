/**
 * @description The source of truth for dispatch: a scheduled batch that finds every Queued request
 * that should be running and isn't, and enqueues its next attempt.
 *
 * It picks up:
 * - Requests that are due and that no job owns: retries due more than 10 minutes after their last
 *   attempt, requests submitted beyond the enqueue limit, and retries the Finalizer couldn't
 *   enqueue (the chain was too deep).
 * - Orphans: requests due more than 15 minutes ago that are still Queued with a token, because
 *   their job and its Finalizer both died. The docs warn a Finalizer can fail to run. Dispatching
 *   writes a new token, so if the old job ever runs it does nothing.
 *
 * Batch scope is 1: a batch execute is asynchronous, so it may enqueue only one Queueable.
 * IntegrationRequests.dispatch dead-letters a request enqueued twice its attempt cap, so a request
 * that kills its own job and Finalizer every time can't loop forever.
 *
 * Schedule it with IntegrationSweeper.schedule(): every 15 minutes, as four hourly cron entries,
 * because a cron expression can't say "every 15 minutes".
 */
public inherited sharing class IntegrationSweeper implements Database.Batchable<SObject>, Schedulable {
  /** @description Prefix of the scheduled jobs' names, used by schedule() and unschedule(). */
  public static final String JOB_NAME = 'apex-resilience sweeper';
  /** @description A Queued request due this many minutes ago with a token is an orphan. */
  public static final Integer ORPHAN_MINUTES = 15;
  private static final List<Integer> SCHEDULE_MINUTES = new List<Integer>{
    0,
    15,
    30,
    45
  };

  /**
   * @description Selects due requests that no job owns, and orphans.
   * @param context the batch context
   * @return the requests to dispatch
   */
  public Database.QueryLocator start(Database.BatchableContext context) {
    Datetime now = System.now();
    Datetime orphanCutoff = now.addMinutes(-ORPHAN_MINUTES);
    return Database.getQueryLocator(
      [
        SELECT
          Id,
          Integration__c,
          Status__c,
          NextAttemptAt__c,
          MaxAttempts__c,
          Dispatches__c,
          DispatchToken__c
        FROM IntegrationRequest__c
        WHERE
          Status__c = :IntegrationDispatcher.QUEUED
          AND (NextAttemptAt__c = NULL
          OR (NextAttemptAt__c <= :now
          AND (DispatchToken__c = NULL
          OR NextAttemptAt__c <= :orphanCutoff)))
        WITH SYSTEM_MODE
        ORDER BY NextAttemptAt__c
      ]
    );
  }

  /**
   * @description Enqueues the next attempt of each request in the scope (one, see the class doc).
   * @param context the batch context
   * @param scope the requests
   */
  public void execute(
    Database.BatchableContext context,
    List<IntegrationRequest__c> scope
  ) {
    IntegrationRequests.dispatch(scope);
  }

  /**
   * @description Nothing to do after the last scope.
   * @param context the batch context
   */
  public void finish(Database.BatchableContext context) {
    // Each request is dispatched in its own scope; there's nothing to summarise.
    return;
  }

  /**
   * @description Runs the sweep when the schedule fires.
   * @param context the schedule context
   */
  public void execute(SchedulableContext context) {
    Database.executeBatch(new IntegrationSweeper(), 1);
  }

  /**
   * @description Schedules the sweeper every 15 minutes.
   * @return the four CronTrigger Ids
   * @throws AsyncException if the sweeper is already scheduled; call unschedule() first
   */
  public static List<Id> schedule() {
    List<Id> jobIds = new List<Id>();
    for (Integer minute : SCHEDULE_MINUTES) {
      jobIds.add(
        System.schedule(
          JOB_NAME + ' :' + String.valueOf(minute).leftPad(2, '0'),
          '0 ' + minute + ' * * * ?',
          new IntegrationSweeper()
        )
      );
    }
    return jobIds;
  }

  /**
   * @description Removes every scheduled sweeper job.
   * @return how many scheduled jobs were removed
   */
  public static Integer unschedule() {
    String namePattern = JOB_NAME + '%';
    List<CronTrigger> triggers = [
      SELECT Id
      FROM CronTrigger
      WHERE CronJobDetail.Name LIKE :namePattern
      WITH SYSTEM_MODE
    ];
    for (CronTrigger scheduled : triggers) {
      System.abortJob(scheduled.Id);
    }
    return triggers.size();
  }
}
