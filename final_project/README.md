# ITMO 444 Final Project: Resume Builder on AWS

Sangwon Park, A20498938

A user uploads a resume and a job description as .txt files. Gemini writes a one page resume in the Harvard style. The user can read it on the page, download it as a .docx file, or get a download link by email through Amazon SNS.

The full report, with screenshots, test results and the short answers, is in [Final.md](../Final.md).

## Architecture

- One Application Load Balancer in two Availability Zones
- An uploader tier on port 8080 and a viewer tier on port 8081, each in its own Auto Scaling Group with one t3.micro instance
- S3 keeps every resume as a .json file for the page and a .docx file for the download. A lifecycle rule deletes them after 1 day.
- SSM Parameter Store keeps the Gemini key as a SecureString. Only the uploader role can read it.
- SNS emails the download link. A filter policy makes sure each person gets only their own link.

## Files

| File | What it is |
|---|---|
| create_app_stack.sh | Builds the whole stack. Every change I made is marked with a FINAL PROJECT comment. |
| delete_app_stack.sh | Deletes the stack and the S3 bucket. Unchanged from lab04. |
| cleanup_project.sh | Deletes the SNS topic and the SSM parameter when the project is finished. |
| uploader-app/, viewer-app/ | The two apps and their unit tests, copied from the handout. app.js is not changed. |
| samples/ | The sample resume and job description from the handout. No real personal data. |
| integration_test.sh | Tests the live stack end to end in 9 checks. |
| sli_test.sh | Measures page response times against my SLO. |
| integration_test_result.txt, sli_test_result.txt | Saved output of the two tests. |

To list every change in the create script:

```
grep -n 'FINAL PROJECT' create_app_stack.sh
```

## What I changed beyond the handout

1. Chrome and Safari apply the uploader's CSP rule form-action 'self' to the redirect after an upload. Port 8081 is a different origin from port 8080, so the browser stopped there. Without changing app.js, the 8080 listener now also sends /resume/* to the viewer target group, and the uploader redirects to port 8080. VIEWER_REDIRECT_PORT in .env sets this.
2. Node.js 22 instead of the old nodejs package, because the AWS SDK v3 no longer supports Node.js 18.
3. A health check grace period of 300 seconds instead of 120, because the first boot now installs Node.js 22 and more npm packages.
4. An integration test and an SLI test against the live load balancer, because the unit tests from the handout use fakes.

## How to run

Prerequisites: the AWS CLI with credentials for us-east-2, the default VPC, the EC2 key pair and the app security group from lab04, and a free Gemini API key from Google AI Studio. Run every step from this folder, in one shell.

1. Create .env with the settings listed below. It is not in Git, and the Gemini key never goes in it.
2. Save the Gemini key in SSM. read -rs keeps the key off the screen and out of the shell history.

   ```
   export $(grep -v '^#' .env | xargs)
   read -rs -p "Gemini key: " GEMINI_KEY; echo
   aws ssm put-parameter --name "$GEMINI_KEY_PARAM" --type SecureString --key-id alias/aws/ssm \
     --value "$GEMINI_KEY" --overwrite --region "$AWS_REGION"
   unset GEMINI_KEY
   ```

3. Create the SNS topic. Its ARN must match SNS_TOPIC_ARN in .env.

   ```
   aws sns create-topic --name "$SNS_TOPIC_NAME" --region "$AWS_REGION"
   ```

4. Build the stack, then wait two to three minutes until both target groups are healthy.

   ```
   ./create_app_stack.sh
   ```

5. Run the tests. Each integration run uses one Gemini call.

   ```
   ./integration_test.sh
   ./sli_test.sh
   ```

6. Delete the stack. Run cleanup_project.sh only when the project is finished, not every time you rebuild.

   ```
   ./delete_app_stack.sh
   ./cleanup_project.sh
   ```

## Settings in .env

Names only. The values belong to my account and are not in this repo.

- AWS_REGION, AZ_A, AZ_B, AMI_ID, INSTANCE_TYPE, KEY_NAME, APP_SECURITY_GROUP_ID, BUCKET_NAME, ALB_NAME, ALB_SG_NAME
- UPLOADER_ROLE_NAME, UPLOADER_PROFILE_NAME, UPLOADER_LT_NAME, UPLOADER_TG_NAME, UPLOADER_ASG_NAME, UPLOADER_LISTENER_PORT
- VIEWER_ROLE_NAME, VIEWER_PROFILE_NAME, VIEWER_LT_NAME, VIEWER_TG_NAME, VIEWER_ASG_NAME, VIEWER_LISTENER_PORT, VIEWER_REDIRECT_PORT
- GEMINI_KEY_PARAM, GEMINI_MODEL, SNS_TOPIC_NAME, SNS_TOPIC_ARN

## Test results

| Test | Result |
|---|---|
| Unit tests | 13 passed in each app |
| Integration test | 9 of 9 checks passed. One full resume took 9 seconds. |
| SLI test | SLO met. The p95 was 32 ms for the upload page and 72 ms for the resume page, against a target of 120 ms. |
| SLA | Target of 30 seconds per resume, measured at 9 seconds. The services together promise about 98.3% uptime at best. |

The details, including the SLA of each service and the sources, are in the Tests and SLA part of [Final.md](../Final.md).

## Not in this repo, on purpose

.env, the EC2 key file, stack_outputs.env, the generated user-data and policy files, node_modules and test uploads. Some of these contain my account number. The Gemini key is never written to any file.
