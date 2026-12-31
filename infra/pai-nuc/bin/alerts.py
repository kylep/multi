#!/usr/bin/env python3
"""Create or update pai's New Relic alerts. Safe to run repeatedly.

Needs NEW_RELIC_API_KEY (a user key, NRAK-...). Emails go to the account's first
email destination, so no address appears here. Conditions are matched by name;
one that is in New Relic but not in this list is reported and left alone.
"""
import http.client
import json
import os
import sys

POLICY = "pai"
HOUR = 3600


def silent(name, query, after, why):
    """Fires when data that should keep arriving stops."""
    return {"name": name, "query": query, "why": why, "silent_after": after}


def above(name, query, limit, why, window=300, duration=None, missing_is_zero=False):
    """Fires when the query's value is above the limit."""
    return {"name": name, "query": query, "why": why, "limit": limit, "window": window,
            "duration": duration or window, "missing_is_zero": missing_is_zero}


CONDITIONS = [
    silent("pai has gone silent (4 hours)", "SELECT count(*) FROM Log WHERE hostname = 'pai'", 4 * HOUR,
           "No logs for 4 hours: pai has lost power or internet, or Fluent Bit has stopped. "
           "Check `ssh pai`, then `systemctl status fluent-bit`."),
    silent("A nightly backup did not finish",
           "SELECT count(*) FROM Log WHERE logtype = 'pod' AND message LIKE '%backup_uploaded%' FACET namespace_name", 26 * HOUR,
           "No encrypted backup has been uploaded from this namespace for 26 hours. "
           "Check `kubectl -n NAMESPACE get jobs` and the failed pod's logs."),
    above("Disk more than 80% full", "SELECT latest(disk_used_percent) FROM Log WHERE syslog_identifier = 'host-health' AND check = 'host'", 80,
          "Find what grew with `sudo du -xh / --max-depth=3 | sort -h | tail`."),
    above("A drive reports a problem",
          "SELECT latest(if(healthy = 0 OR wear_percent > 90 OR spare_percent < 20, 1, 0)) FROM Log WHERE syslog_identifier = 'host-health' AND check = 'drive' FACET drive", 0,
          "Failed its self-check, over 90% worn, or low on spare blocks. Check backups first, then `sudo smartctl -a /dev/DRIVE`."),
    above("Failed SSH login on pai",
          "SELECT count(*) FROM Log WHERE hostname = 'pai' AND syslog_identifier LIKE 'sshd%' "
          "AND (message LIKE 'Failed %' OR message LIKE 'Invalid user %' "
          "OR message LIKE '%authenticating user%' OR message LIKE '%maximum authentication attempts%')", 0,
          "Someone failed to log in over SSH. Find the source IP with `sudo journalctl -t sshd-session --since '-1 hour'`.",
          window=60, missing_is_zero=True),
    above("Unexpected SSH login to pai",
          "SELECT count(*) FROM Log WHERE hostname = 'pai' AND syslog_identifier LIKE 'sshd%' "
          "AND message LIKE 'Accepted %' AND message NOT LIKE 'Accepted publickey for % from 192.168.2.%'", 0,
          "Someone logged in with a password, or from outside the LAN. If it wasn't you, take pai off the network, "
          "then check `last` and `sudo journalctl -t sshd-session`.",
          window=60, missing_is_zero=True),
    above("An account changed on pai",
          "SELECT count(*) FROM Log WHERE hostname = 'pai' "
          "AND syslog_identifier IN ('useradd', 'usermod', 'userdel', 'gpasswd', 'passwd', 'chpasswd')", 0,
          "A user, password or group membership changed. Installing a package can do this. Check "
          "`sudo journalctl -t useradd -t usermod -t userdel -t gpasswd -t passwd -t chpasswd`.",
          window=60, missing_is_zero=True),
    above("Security updates are stuck", "SELECT latest(security_updates_days) FROM Log WHERE syslog_identifier = 'host-health' AND check = 'host'", 3,
          "Waiting for over 3 days, though they should install daily. Check `/var/log/unattended-upgrades/`."),
    above("A pod keeps crashing",
          "SELECT count(*) FROM InfrastructureEvent WHERE category = 'kubernetes' AND `event.reason` = 'BackOff' FACET `event.involvedObject.namespace`, `event.involvedObject.name`", 5,
          "Kubernetes keeps restarting it. Check `kubectl describe pod` for the reason; OOMKilled means it needs more memory.",
          window=900, missing_is_zero=True),
    above("Agent runs are failing",
          "SELECT count(*) FROM AgentRun WHERE state IN ('failed', 'timed_out', 'dlq') FACET agent", 2,
          "Three or more of this agent's runs failed within an hour. Query `FROM AgentRun SELECT failure_kind, model, run_id`.",
          window=HOUR, missing_is_zero=True),
    silent("No scheduled agent run for 3 hours", "SELECT count(*) FROM AgentRun WHERE trigger = 'schedule'", 3 * HOUR,
           "run-summarizer runs hourly, so the scheduler, the dispatcher or Kafka has stopped. It went unnoticed for 12 days "
           "in December 2026. Check `kubectl -n agent-platform logs deploy/ap-dispatcher`."),
    above("A platform credential stopped working",
          "SELECT latest(if(status = 'invalid', 1, 0)) FROM AgentCredential FACET name", 0,
          "It has failed its check for 30 minutes. If several fail at once, suspect pai's internet connection. "
          "Otherwise update it in Settings, Connections.", window=600, duration=1800),
    above("Kafka messages are piling up", "SELECT latest(lag) FROM AgentKafkaLag FACET consumer_group", 100,
          "A service has stopped keeping up for 30 minutes. Check that deployment's logs.", window=600, duration=1800),
]


def gql(query, **variables):
    # Certificates are checked by default since Python 3.4.3; the rule is about older ones.
    # nosemgrep: python.lang.security.audit.httpsconnection-detected.httpsconnection-detected
    connection = http.client.HTTPSConnection("api.newrelic.com", timeout=30)
    connection.request("POST", "/graphql", json.dumps({"query": query, "variables": variables}),
                       {"Content-Type": "application/json", "API-Key": os.environ["NEW_RELIC_API_KEY"]})
    response = connection.getresponse()
    if response.status != 200:
        sys.exit(f"New Relic answered HTTP {response.status}")
    answer = json.load(response)
    if answer.get("errors"):
        sys.exit("New Relic: " + "; ".join(e["message"] for e in answer["errors"]))
    return answer["data"]


def account_id():
    if os.environ.get("NEW_RELIC_ACCOUNT_ID"):
        return int(os.environ["NEW_RELIC_ACCOUNT_ID"])
    accounts = [a for a in gql("{actor{accounts{id name}}}")["actor"]["accounts"] if "Storage Account" not in a["name"]]
    if len(accounts) != 1:
        sys.exit("Set NEW_RELIC_ACCOUNT_ID: this key sees more than one account.")
    return accounts[0]["id"]


def condition_input(c):
    body = {
        "name": c["name"], "description": c["why"], "enabled": True, "nrql": {"query": c["query"]},
        "violationTimeLimitSeconds": 3 * 24 * HOUR,
    }
    if "silent_after" in c:
        # The threshold can't be crossed: only silence opens this one.
        term = {"operator": "BELOW", "threshold": 0, "thresholdDuration": 300}
        body["signal"] = {"aggregationWindow": 300, "aggregationMethod": "EVENT_FLOW", "aggregationDelay": 120}
        body["expiration"] = {"expirationDuration": c["silent_after"], "openViolationOnExpiration": True,
                              "closeViolationsOnExpiration": False}
    else:
        term = {"operator": "ABOVE", "threshold": c["limit"], "thresholdDuration": c["duration"]}
        body["signal"] = {"aggregationWindow": c["window"], "aggregationMethod": "EVENT_TIMER", "aggregationTimer": 60}
        if c["missing_is_zero"]:
            body["signal"].update(fillOption="STATIC", fillValue=0)
        # A facet that stops reporting, such as a deleted pod, closes its alert.
        body["expiration"] = {"expirationDuration": max(2 * HOUR, 2 * c["window"]),
                              "openViolationOnExpiration": False, "closeViolationsOnExpiration": True}
    body["terms"] = [{**term, "priority": "CRITICAL", "thresholdOccurrences": "ALL"}]
    return body


def ensure_policy(account):
    found = gql("query($a:Int!,$n:String!){actor{account(id:$a){alerts{policiesSearch(searchCriteria:{name:$n}){policies{id name}}}}}}",
                a=account, n=POLICY)["actor"]["account"]["alerts"]["policiesSearch"]["policies"]
    if found:
        return found[0]["id"]
    policy = gql("mutation($a:Int!,$n:String!){alertsPolicyCreate(accountId:$a,policy:{name:$n,incidentPreference:PER_CONDITION_AND_TARGET}){id}}",
                 a=account, n=POLICY)["alertsPolicyCreate"]["id"]
    destinations = gql("query($a:Int!){actor{account(id:$a){aiNotifications{destinations(filters:{type:EMAIL}){entities{id}}}}}}",
                       a=account)["actor"]["account"]["aiNotifications"]["destinations"]["entities"]
    if not destinations:
        sys.exit("Add an email destination in New Relic first (Alerts, Destinations).")
    channel = gql("""mutation($a:Int!,$d:ID!){aiNotificationsCreateChannel(accountId:$a,channel:{type:EMAIL,name:"pai alerts",product:IINT,
        destinationId:$d,properties:[{key:"subject",value:"pai: {{ issueTitle }}"}]}){channel{id} error{... on AiNotificationsResponseError{description}}}}""",
                  a=account, d=destinations[0]["id"])["aiNotificationsCreateChannel"]
    if not channel["channel"]:
        sys.exit(f"Could not create the email channel: {channel['error']}")
    flow = gql("""mutation($a:Int!,$c:ID!,$p:[String!]!){aiWorkflowsCreateWorkflow(accountId:$a,createWorkflowData:{name:"pai alerts",
        workflowEnabled:true,destinationsEnabled:true,enrichmentsEnabled:false,mutingRulesHandling:DONT_NOTIFY_FULLY_MUTED_ISSUES,
        destinationConfigurations:[{channelId:$c}],issuesFilter:{type:FILTER,name:"pai",
        predicates:[{attribute:"labels.policyIds",operator:EXACTLY_MATCHES,values:$p}]}}){workflow{id} errors{description}}}""",
               a=account, c=channel["channel"]["id"], p=[policy])["aiWorkflowsCreateWorkflow"]
    if flow["errors"]:
        sys.exit(f"Could not create the workflow: {flow['errors']}")
    return policy


def main():
    account = account_id()
    policy = ensure_policy(account)
    existing = {c["name"]: c["id"] for c in gql(
        "query($a:Int!,$p:ID!){actor{account(id:$a){alerts{nrqlConditionsSearch(searchCriteria:{policyId:$p}){nrqlConditions{id name}}}}}}",
        a=account, p=policy)["actor"]["account"]["alerts"]["nrqlConditionsSearch"]["nrqlConditions"]}
    for c in CONDITIONS:
        if c["name"] in existing:
            gql("mutation($a:Int!,$i:ID!,$c:AlertsNrqlConditionUpdateStaticInput!){alertsNrqlConditionStaticUpdate(accountId:$a,id:$i,condition:$c){id}}",
                a=account, i=existing.pop(c["name"]), c=condition_input(c))
            print("updated", c["name"])
        else:
            gql("mutation($a:Int!,$p:ID!,$c:AlertsNrqlConditionStaticInput!){alertsNrqlConditionStaticCreate(accountId:$a,policyId:$p,condition:$c){id}}",
                a=account, p=policy, c=condition_input(c))
            print("created", c["name"])
    for name in existing:
        print("not in this file, left alone:", name)


if __name__ == "__main__":
    main()
