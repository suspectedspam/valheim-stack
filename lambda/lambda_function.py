import os
import boto3

REGION = os.environ.get("AWS_REGION", "us-west-2")
ec2 = boto3.client("ec2", region_name=REGION)
ssm = boto3.client("ssm", region_name=REGION)

LT_NAME = os.environ.get("LAUNCH_TEMPLATE_NAME", "valheim-lt-cdk")
INSTANCE_NAME_TAG = os.environ.get("INSTANCE_NAME_TAG", "valheim-server")
LAUNCH_TOKEN_PARAM = os.environ["LAUNCH_TOKEN_PARAM"]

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


def get_active_instances():
    resp = ec2.describe_instances(
        Filters=[
            {"Name": "tag:Name", "Values": [INSTANCE_NAME_TAG]},
            {"Name": "instance-state-name", "Values": ["pending", "running"]},
        ]
    )
    return [i["InstanceId"] for r in resp["Reservations"] for i in r["Instances"]]


def lambda_handler(event, context):
    params = event.get("queryStringParameters") or {}
    if params.get("token") != get_launch_token():
        return text_resp(403, "Forbidden: invalid token")

    action = params.get("action", "start")
    method = event.get("requestContext", {}).get("http", {}).get("method", "GET")
    active = get_active_instances()

    # --- STOP FLOW ---
    if action == "stop":
        if not active:
            return text_resp(200, "No Valheim server is currently running.")

        if method != "POST":
            html = f"""<!doctype html>
<html><body style="font-family:sans-serif;padding:2rem;">
  <h2>Shut down Valheim Server ({INSTANCE_NAME_TAG})?</h2>
  <p>Active instance(s): <code>{', '.join(active)}</code></p>
  <form method="POST">
    <button type="submit" style="padding:10px 20px;font-size:16px;background:#c0392b;color:#fff;border:none;border-radius:4px;cursor:pointer;">
      Confirm Shutdown
    </button>
  </form>
</body></html>"""
            return {"statusCode": 200, "headers": {"Content-Type": "text/html; charset=utf-8"}, "body": html}

        ec2.terminate_instances(InstanceIds=active)
        return text_resp(
            200,
            f"Shutting down Valheim server ({', '.join(active)}). World will sync to S3 and Discord will post when offline.",
        )

    # --- START FLOW ---
    if active:
        return text_resp(200, f"Valheim server is already running ({active[0]}). Check Discord for the IP.")

    ec2.run_instances(
        LaunchTemplate={"LaunchTemplateName": LT_NAME, "Version": "$Latest"},
        MinCount=1,
        MaxCount=1,
    )
    return text_resp(200, "Valheim server is starting up! Check Discord in ~3 minutes for the IP.")
