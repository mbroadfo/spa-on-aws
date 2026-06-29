import json
import os


def handler(event, context):
    """Minimal Lambda handler — replace with your application logic."""
    return {
        "statusCode": 200,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps({"message": "ok"}),
    }
