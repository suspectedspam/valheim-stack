import json
import os
import re
import urllib.request
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

try:
    from zoneinfo import ZoneInfo
    PACIFIC = ZoneInfo("America/Los_Angeles")
except Exception:  # no time zone data: email falls back to UTC
    PACIFIC = None

REGION = os.environ.get("AWS_REGION", "us-west-2")
TOPIC_ARN = os.environ["TOPIC_ARN"]
WEBHOOK_PARAM = os.environ["WEBHOOK_PARAM"]
WINDOW = int(os.environ.get("WINDOW_MIN", "1")) * 60
LEAD = int(os.environ.get("WARN_LEAD_MIN", "5")) * 60
LIMITS = {
    "prod": int(os.environ.get("PROD_LIMIT_MIN", "360")) * 60,
    "gamma": int(os.environ.get("GAMMA_LIMIT_MIN", "45")) * 60,
}
GAMMA_STACK = "ValheimGammaStack"
GAMMA_STACK_LIMIT = int(os.environ.get("GAMMA_STACK_LIMIT_MIN", "60")) * 60
TIME_TAG = re.compile(r"\{t:(\d+)\}")

ec2 = boto3.client("ec2", region_name=REGION)
cfn = boto3.client("cloudformation", region_name=REGION)
sns = boto3.client("sns", region_name=REGION)
ssm = boto3.client("ssm", region_name=REGION)


def crossed(age, limit):
    # True only in the first window after the limit, so each problem alerts once.
    return limit <= age < limit + WINDOW


def ts(dt):
    # Time placeholder: Discord shows it in each reader's time zone, email in Pacific.
    return "{t:%d}" % int(dt.timestamp())


def for_email(text):
    def local(m):
        dt = datetime.fromtimestamp(int(m.group(1)), timezone.utc)
        if PACIFIC:
            return dt.astimezone(PACIFIC).strftime("%Y-%m-%d %H:%M %Z")
        return dt.strftime("%Y-%m-%d %H:%M UTC")
    return TIME_TAG.sub(local, text)


def for_discord(text):
    return TIME_TAG.sub(r"<t:\1:f>", text)


def notify(subject, msg):
    sns.publish(TopicArn=TOPIC_ARN, Subject=subject[:100], Message=for_email(msg))
    try:
        url = ssm.get_parameter(Name=WEBHOOK_PARAM, WithDecryption=True)["Parameter"]["Value"]
        body = json.dumps({"content": f"⚠️ **{subject}**\n{for_discord(msg)}", "flags": 4}).encode()
        req = urllib.request.Request(url, data=body, method="POST", headers={
            "Content-Type": "application/json",
            "User-Agent": "valheim-monitor/1.0",
        })
        urllib.request.urlopen(req, timeout=10).read()
    except Exception as e:
        print(f"DISCORD_FAILED {type(e).__name__}: {e}")


def check_servers(now, alerts):
    pages = ec2.get_paginator("describe_instances").paginate(Filters=[
        {"Name": "tag:Project", "Values": ["valheim"]},
        {"Name": "instance-state-name", "Values": ["pending", "running"]},
    ])
    for page in pages:
        for r in page["Reservations"]:
            for i in r["Instances"]:
                tags = {t["Key"]: t["Value"] for t in i.get("Tags", [])}
                stage = tags.get("Stage", "unknown")
                hard = tags.get("max-runtime", "")
                limit = LIMITS.get(stage, LIMITS["gamma"])
                if stage != "prod" and hard.isdigit():
                    limit = max(int(hard) * 60 - LEAD, WINDOW)
                age = (now - i["LaunchTime"]).total_seconds()
                if crossed(age, limit):
                    stop = f" Hard stop at {hard} min." if hard.isdigit() else ""
                    alerts.append((
                        f"Valheim {stage} server up {limit // 60} min",
                        f"{tags.get('Name', '?')} ({i['InstanceId']}) launched {ts(i['LaunchTime'])}.{stop}",
                    ))


def sweep_expired(now, alerts):
    # Delete non-prod valheim stacks whose expires-at tag has passed.
    for page in cfn.get_paginator("describe_stacks").paginate():
        for s in page["Stacks"]:
            tags = {t["Key"]: t["Value"] for t in s.get("Tags", [])}
            exp, stage = tags.get("expires-at"), tags.get("Stage", "")
            if tags.get("Project") != "valheim" or not exp or not stage or stage == "prod":
                continue
            if s["StackStatus"] == "DELETE_IN_PROGRESS":
                continue
            try:
                when = datetime.strptime(exp, "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc)
            except ValueError:
                continue
            if now < when:
                continue
            name = s["StackName"]
            try:
                ids = [i["InstanceId"]
                       for p in ec2.get_paginator("describe_instances").paginate(Filters=[
                           {"Name": "tag:Project", "Values": ["valheim"]},
                           {"Name": "tag:Stage", "Values": [stage]},
                           {"Name": "instance-state-name", "Values": ["pending", "running", "stopping", "stopped"]},
                       ])
                       for r in p["Reservations"] for i in r["Instances"]]
                if ids:
                    ec2.terminate_instances(InstanceIds=ids)
                cfn.delete_stack(StackName=name)
                alerts.append((
                    f"Deleted expired stack {name}",
                    f"Expired {ts(when)}. Servers ended: {', '.join(ids) or 'none'}. Stack delete started.",
                ))
            except ClientError as e:
                alerts.append((f"Could not delete expired stack {name}", f"{type(e).__name__}: {e}"))


def check_gamma(now, alerts):
    gamma_exists = True
    try:
        stack = cfn.describe_stacks(StackName=GAMMA_STACK)["Stacks"][0]
        created = stack["CreationTime"]
        exp = {t["Key"]: t["Value"] for t in stack.get("Tags", [])}.get("expires-at")
        when = None
        if exp:
            try:
                when = datetime.strptime(exp, "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc)
            except ValueError:
                when = None
        if when:
            if crossed((now - when).total_seconds() + LEAD, 0):
                alerts.append((
                    f"Valheim Gamma stack expires in {LEAD // 60} min",
                    f"{GAMMA_STACK} is {stack['StackStatus']}, created {ts(created)}. It is deleted at {ts(when)}.",
                ))
        elif crossed((now - created).total_seconds(), GAMMA_STACK_LIMIT):
            alerts.append((
                f"Valheim Gamma stack up {GAMMA_STACK_LIMIT // 60} min",
                f"{GAMMA_STACK} is {stack['StackStatus']}, created {ts(created)}, and has no expiry. "
                f"Destroy it: npx cdk destroy {GAMMA_STACK}",
            ))
    except ClientError as e:
        if "does not exist" not in str(e):
            raise
        gamma_exists = False

    # A leftover Gamma EIP alerts once an hour until it is released.
    if not gamma_exists and now.minute < WINDOW // 60:
        addrs = ec2.describe_addresses(Filters=[{"Name": "tag:Stage", "Values": ["gamma"]}])["Addresses"]
        ips = [a["PublicIp"] for a in addrs]
        if ips:
            alerts.append((
                "Leftover Valheim Gamma Elastic IP",
                f"{', '.join(ips)} has no Gamma stack and is billed hourly until released.",
            ))


def scheduled_time(event):
    # The schedule's own time, so ages land on whole minutes even if a run starts late.
    if isinstance(event, dict) and isinstance(event.get("time"), str):
        try:
            return datetime.strptime(event["time"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        except ValueError:
            pass
    return datetime.now(timezone.utc)


def handler(event, context):
    now = scheduled_time(event)
    alerts = []
    if isinstance(event, dict) and event.get("test"):
        alerts.append(("Valheim monitor test", f"If you can read this, email and Discord alerts work. Sent {ts(now)}."))
    check_servers(now, alerts)
    sweep_expired(now, alerts)
    check_gamma(now, alerts)
    for subject, msg in alerts:
        print(f"ALERT {subject}")
        notify(subject, msg)
    return {"alerts": len(alerts)}
