import os
import boto3

REGION = os.environ.get("AWS_REGION", "us-west-2")
ec2 = boto3.client("ec2", region_name=REGION)
ssm = boto3.client("ssm", region_name=REGION)

LT_NAME = os.environ.get("LAUNCH_TEMPLATE_NAME", "valheim-lt-cdk")
INSTANCE_NAME_TAG = os.environ.get("INSTANCE_NAME_TAG", "valheim-server")
LAUNCH_TOKEN_PARAM = os.environ["LAUNCH_TOKEN_PARAM"]

UP_STATES = ("pending", "running")
DOWN_STATES = ("shutting-down", "stopping")

_cached_token = None


def get_launch_token():
    global _cached_token
    if _cached_token is None:
        resp = ssm.get_parameter(Name=LAUNCH_TOKEN_PARAM, WithDecryption=True)
        _cached_token = resp["Parameter"]["Value"]
    return _cached_token


def text_resp(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "text/plain; charset=utf-8"},
        "body": body,
    }


def confirm_page(title, detail, label, color):
    html = f"""<!doctype html>
<html><body style="font-family:sans-serif;padding:2rem;">
  <h2>{title}</h2>
  <p>{detail}</p>
  <form method="POST">
    <button type="submit" style="padding:10px 20px;font-size:16px;background:{color};color:#fff;border:none;border-radius:4px;cursor:pointer;">
      {label}
    </button>
  </form>
</body></html>"""
    return {"statusCode": 200, "headers": {"Content-Type": "text/html; charset=utf-8"}, "body": html}


def get_instances():
    resp = ec2.describe_instances(
        Filters=[
            {"Name": "tag:Name", "Values": [INSTANCE_NAME_TAG]},
            {"Name": "instance-state-name", "Values": list(UP_STATES + DOWN_STATES)},
        ]
    )
    up, down = [], []
    for r in resp["Reservations"]:
        for i in r["Instances"]:
            (up if i["State"]["Name"] in UP_STATES else down).append(i["InstanceId"])
    return up, down


def lambda_handler(event, context):
    params = event.get("queryStringParameters") or {}
    if params.get("token") != get_launch_token():
        return text_resp(403, "Forbidden: invalid token")

    http = event.get("requestContext", {}).get("http", {})
    method = http.get("method", "GET")
    agent = http.get("userAgent", "unknown")
    action = params.get("action", "start")
    up, down = get_instances()

    # --- STOP FLOW ---
    if action == "stop":
        if not up:
            return text_resp(200, "No Valheim server is currently running.")
        if method != "POST":
            return confirm_page(
                f"Shut down Valheim Server ({INSTANCE_NAME_TAG})?",
                f"Active instance(s): <code>{', '.join(up)}</code>",
                "Confirm Shutdown",
                "#c0392b",
            )
        ec2.terminate_instances(InstanceIds=up)
        print(f"STOP terminated={up} agent={agent}")
        return text_resp(
            200,
            f"Shutting down Valheim server ({', '.join(up)}). World will sync to S3 and Discord will post when offline.",
        )

    # --- START FLOW ---
    if up:
        return text_resp(200, f"Valheim server is already running ({up[0]}). Check Discord for the IP.")
    if down:
        return text_resp(200, "The last Valheim server is still shutting down and saving the world. Try again in 2 minutes.")
    if method != "POST":
        return confirm_page(
            f"Start Valheim Server ({INSTANCE_NAME_TAG})?",
            "Startup takes about 3 minutes. Discord will post the IP.",
            "Start Server",
            "#27ae60",
        )

    resp = ec2.run_instances(
        LaunchTemplate={"LaunchTemplateName": LT_NAME, "Version": "$Latest"},
        MinCount=1,
        MaxCount=1,
    )
    print(f"START launched={resp['Instances'][0]['InstanceId']} agent={agent}")
    return text_resp(200, "Valheim server is starting up! Check Discord in ~3 minutes for the IP.")
