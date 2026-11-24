#!/bin/bash
# Part H: delete the two things that live outside create_app_stack.sh and delete_app_stack.sh,
# the SNS topic and the SSM parameter with the Gemini key.
# Run this once, only when the whole project is finished (not every time you rebuild).
set -e

export $(grep -v '^#' .env | xargs)

echo "== Deleting the SNS topic (this also removes every subscription on it) =="
aws sns delete-topic --topic-arn "$SNS_TOPIC_ARN" --region "$AWS_REGION"
echo "Topic $SNS_TOPIC_NAME deleted."

echo "== Deleting the SSM parameter that holds the Gemini key =="
FOUND=$(aws ssm describe-parameters --region "$AWS_REGION" \
  --parameter-filters "Key=Name,Values=$GEMINI_KEY_PARAM" \
  --query 'Parameters[0].Name' --output text)
if [ "$FOUND" = "$GEMINI_KEY_PARAM" ]; then
  aws ssm delete-parameter --name "$GEMINI_KEY_PARAM" --region "$AWS_REGION"
  echo "Parameter $GEMINI_KEY_PARAM deleted."
else
  echo "Parameter $GEMINI_KEY_PARAM was already gone."
fi

echo "Project cleanup complete."
