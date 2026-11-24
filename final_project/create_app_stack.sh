#!/bin/bash
set -e

export $(grep -v '^#' .env | xargs)

# FINAL PROJECT E2: account id, needed for the ARN of the SSM parameter
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo "== S3 bucket =="
if aws s3api head-bucket --bucket "$BUCKET_NAME" --region "$AWS_REGION" 2>/dev/null; then
  echo "Bucket already exists, skipping."
else
  aws s3api create-bucket \
    --bucket "$BUCKET_NAME" \
    --region "$AWS_REGION" \
    --create-bucket-configuration LocationConstraint="$AWS_REGION"
fi

# FINAL PROJECT E4: resumes are personal data, so S3 deletes everything under resumes/ after 1 day.
# The rule is created here, because delete_app_stack.sh deletes the bucket and the rule with it.
echo "== S3 lifecycle rule (resumes/ expires after 1 day) =="
aws s3api put-bucket-lifecycle-configuration \
  --bucket "$BUCKET_NAME" \
  --region "$AWS_REGION" \
  --lifecycle-configuration '{"Rules":[{"ID":"expire-resumes-after-1-day","Filter":{"Prefix":"resumes/"},"Status":"Enabled","Expiration":{"Days":1}}]}' > /dev/null
echo "Lifecycle rule set."

cat > trust-policy.json << 'EOF'
{ "Version": "2012-10-17", "Statement": [
  { "Effect": "Allow", "Principal": { "Service": "ec2.amazonaws.com" }, "Action": "sts:AssumeRole" }
] }
EOF

echo "== Uploader role (PutObject on resumes/*, GetParameter on the Gemini key) =="

aws iam create-role \
  --role-name "$UPLOADER_ROLE_NAME" \
  --assume-role-policy-document file://trust-policy.json 2>/dev/null || echo "Role exists, skipping."

# FINAL PROJECT E2: the uploader saves resumes/<id>.json and resumes/<id>.docx (PutObjectCommand)
# and reads the Gemini key from SSM (GetParameterCommand). It needs nothing else.
cat > uploader-policy.json << EOF
{ "Version": "2012-10-17", "Statement": [
  { "Sid": "WriteResumesOnly", "Effect": "Allow", "Action": ["s3:PutObject"], "Resource": "arn:aws:s3:::${BUCKET_NAME}/resumes/*" },
  { "Sid": "ReadGeminiKeyOnly", "Effect": "Allow", "Action": ["ssm:GetParameter"], "Resource": "arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter${GEMINI_KEY_PARAM}" }
] }
EOF

aws iam put-role-policy \
  --role-name "$UPLOADER_ROLE_NAME" \
  --policy-name "${UPLOADER_ROLE_NAME}-policy" \
  --policy-document file://uploader-policy.json

aws iam create-instance-profile \
  --instance-profile-name "$UPLOADER_PROFILE_NAME" 2>/dev/null || echo "Profile exists, skipping."

aws iam add-role-to-instance-profile \
  --instance-profile-name "$UPLOADER_PROFILE_NAME" \
  --role-name "$UPLOADER_ROLE_NAME" 2>/dev/null || true


echo "== Viewer role (GetObject on resumes/*, SNS on one topic) =="

aws iam create-role \
  --role-name "$VIEWER_ROLE_NAME" \
  --assume-role-policy-document file://trust-policy.json 2>/dev/null || echo "Role exists, skipping."

# FINAL PROJECT E2: the viewer reads resumes/<id>.json and signs download links for resumes/<id>.docx
# (GetObjectCommand), and emails links through one SNS topic (ListSubscriptionsByTopic, Subscribe, Publish).
# No s3:ListBucket on purpose (Section 9.2).
cat > viewer-policy.json << EOF
{ "Version": "2012-10-17", "Statement": [
  { "Sid": "ReadResumesOnly", "Effect": "Allow", "Action": ["s3:GetObject"], "Resource": "arn:aws:s3:::${BUCKET_NAME}/resumes/*" },
  { "Sid": "EmailThroughOneTopic", "Effect": "Allow", "Action": ["sns:ListSubscriptionsByTopic", "sns:Subscribe", "sns:Publish"], "Resource": "${SNS_TOPIC_ARN}" }
] }
EOF

aws iam put-role-policy \
  --role-name "$VIEWER_ROLE_NAME" \
  --policy-name "${VIEWER_ROLE_NAME}-policy" \
  --policy-document file://viewer-policy.json

aws iam create-instance-profile \
  --instance-profile-name "$VIEWER_PROFILE_NAME" 2>/dev/null || echo "Profile exists, skipping."

aws iam add-role-to-instance-profile \
  --instance-profile-name "$VIEWER_PROFILE_NAME" \
  --role-name "$VIEWER_ROLE_NAME" 2>/dev/null || true

echo "Waiting 15s for IAM propagation..."
sleep 15


echo "== Building user-data from uploader-app/ and viewer-app/ =="

# FINAL PROJECT E3a: the new apps live in uploader-app/ and viewer-app/. app.js is gzipped
# before base64 so the user-data stays under 16 KB. package.json is tiny, so it is only base64 encoded.
UPLOADER_APP_JS_B64=$(gzip -9 -n -c uploader-app/app.js | base64 -w0)
UPLOADER_PKG_JSON_B64=$(base64 -w0 uploader-app/package.json)

# FINAL PROJECT: Node.js 22 instead of the old nodejs package (the AWS SDK v3 no longer supports Node.js 18).
# FINAL PROJECT E3a: on the instance, base64-decode first, then gunzip.
# FINAL PROJECT E3b: new uploader settings VIEWER_PORT, GEMINI_KEY_PARAM and GEMINI_MODEL, all from .env.
cat > user-data-uploader.sh << EOF
#!/bin/bash
dnf update -y
dnf install -y nodejs22 nodejs22-npm || dnf install -y nodejs
node --version
mkdir -p /opt/app
echo "$UPLOADER_APP_JS_B64" | base64 -d | gunzip > /opt/app/app.js
echo "$UPLOADER_PKG_JSON_B64" | base64 -d > /opt/app/package.json
cd /opt/app
npm install --omit=dev

cat > /etc/systemd/system/uploader.service << 'SERVICE'
[Unit]
Description=Uploader App
After=network.target

[Service]
Environment=BUCKET_NAME=$BUCKET_NAME
Environment=AWS_REGION=$AWS_REGION
Environment=PORT=3000
Environment=VIEWER_PORT=$VIEWER_REDIRECT_PORT
Environment=GEMINI_KEY_PARAM=$GEMINI_KEY_PARAM
Environment=GEMINI_MODEL=$GEMINI_MODEL
WorkingDirectory=/opt/app
ExecStart=/usr/bin/node /opt/app/app.js
Restart=always
User=ec2-user

[Install]
WantedBy=multi-user.target
SERVICE

chown -R ec2-user:ec2-user /opt/app
systemctl daemon-reload
systemctl enable uploader.service
systemctl start uploader.service
EOF


# FINAL PROJECT E3a: same as the uploader, gzip app.js before base64
VIEWER_APP_JS_B64=$(gzip -9 -n -c viewer-app/app.js | base64 -w0)
VIEWER_PKG_JSON_B64=$(base64 -w0 viewer-app/package.json)

# FINAL PROJECT: Node.js 22. E3a: base64-decode, then gunzip. E3b: new viewer setting SNS_TOPIC_ARN from .env.
cat > user-data-viewer.sh << EOF
#!/bin/bash
dnf update -y
dnf install -y nodejs22 nodejs22-npm || dnf install -y nodejs
node --version
mkdir -p /opt/app
echo "$VIEWER_APP_JS_B64" | base64 -d | gunzip > /opt/app/app.js
echo "$VIEWER_PKG_JSON_B64" | base64 -d > /opt/app/package.json
cd /opt/app
npm install --omit=dev

cat > /etc/systemd/system/viewer.service << 'SERVICE'
[Unit]
Description=Viewer App
After=network.target

[Service]
Environment=BUCKET_NAME=$BUCKET_NAME
Environment=AWS_REGION=$AWS_REGION
Environment=PORT=3000
Environment=SNS_TOPIC_ARN=$SNS_TOPIC_ARN
WorkingDirectory=/opt/app
ExecStart=/usr/bin/node /opt/app/app.js
Restart=always
User=ec2-user

[Install]
WantedBy=multi-user.target
SERVICE

chown -R ec2-user:ec2-user /opt/app
systemctl daemon-reload
systemctl enable viewer.service
systemctl start viewer.service
EOF

# FINAL PROJECT E3c: print the size of each user-data file, and stop if one is too big
for f in user-data-uploader.sh user-data-viewer.sh; do
  size=$(wc -c < "$f")
  echo "$f: $size bytes (limit 16384)"
  if [ "$size" -ge 16384 ]; then
    echo "ERROR: $f is over the 16 KB user-data limit"
    exit 1
  fi
done


echo "== Building launch template data =="

UPLOADER_USERDATA_B64=$(base64 -w0 user-data-uploader.sh)
VIEWER_USERDATA_B64=$(base64 -w0 user-data-viewer.sh)

cat > uploader-lt-data.json << EOF
{
  "ImageId": "$AMI_ID",
  "InstanceType": "$INSTANCE_TYPE",
  "KeyName": "$KEY_NAME",
  "SecurityGroupIds": ["$APP_SECURITY_GROUP_ID"],
  "IamInstanceProfile": { "Name": "$UPLOADER_PROFILE_NAME" },
  "UserData": "$UPLOADER_USERDATA_B64",
  "TagSpecifications": [
    { "ResourceType": "instance", "Tags": [{ "Key": "Name", "Value": "uploader-app" }] }
  ]
}
EOF

cat > viewer-lt-data.json << EOF
{
  "ImageId": "$AMI_ID",
  "InstanceType": "$INSTANCE_TYPE",
  "KeyName": "$KEY_NAME",
  "SecurityGroupIds": ["$APP_SECURITY_GROUP_ID"],
  "IamInstanceProfile": { "Name": "$VIEWER_PROFILE_NAME" },
  "UserData": "$VIEWER_USERDATA_B64",
  "TagSpecifications": [
    { "ResourceType": "instance", "Tags": [{ "Key": "Name", "Value": "viewer-app" }] }
  ]
}
EOF


echo "== Creating/updating launch templates =="

if aws ec2 describe-launch-templates \
  --launch-template-names "$UPLOADER_LT_NAME" \
  --region "$AWS_REGION" >/dev/null 2>&1; then

  echo "Template $UPLOADER_LT_NAME exists — publishing a new version"

  aws ec2 create-launch-template-version \
    --launch-template-name "$UPLOADER_LT_NAME" \
    --source-version 1 \
    --launch-template-data file://uploader-lt-data.json \
    --region "$AWS_REGION" > /dev/null
else
  aws ec2 create-launch-template \
    --launch-template-name "$UPLOADER_LT_NAME" \
    --launch-template-data file://uploader-lt-data.json \
    --region "$AWS_REGION" > /dev/null
fi


if aws ec2 describe-launch-templates \
  --launch-template-names "$VIEWER_LT_NAME" \
  --region "$AWS_REGION" >/dev/null 2>&1; then

  echo "Template $VIEWER_LT_NAME exists — publishing a new version"

  aws ec2 create-launch-template-version \
    --launch-template-name "$VIEWER_LT_NAME" \
    --source-version 1 \
    --launch-template-data file://viewer-lt-data.json \
    --region "$AWS_REGION" > /dev/null
else
  aws ec2 create-launch-template \
    --launch-template-name "$VIEWER_LT_NAME" \
    --launch-template-data file://viewer-lt-data.json \
    --region "$AWS_REGION" > /dev/null
fi


echo "== Looking up the default VPC and subnets in both AZs =="

VPC_ID=$(aws ec2 describe-vpcs \
  --filters "Name=isDefault,Values=true" \
  --query "Vpcs[0].VpcId" --output text --region "$AWS_REGION")

SUBNET_A=$(aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=$VPC_ID" "Name=availability-zone,Values=$AZ_A" \
  --query "Subnets[0].SubnetId" --output text --region "$AWS_REGION")

SUBNET_B=$(aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=$VPC_ID" "Name=availability-zone,Values=$AZ_B" \
  --query "Subnets[0].SubnetId" --output text --region "$AWS_REGION")

echo "== ALB security group =="

ALB_SECURITY_GROUP_ID=$(aws ec2 describe-security-groups \
  --filters "Name=group-name,Values=$ALB_SG_NAME" "Name=vpc-id,Values=$VPC_ID" \
  --query "SecurityGroups[0].GroupId" --output text --region "$AWS_REGION" 2>/dev/null)

if [ "$ALB_SECURITY_GROUP_ID" = "None" ] || [ -z "$ALB_SECURITY_GROUP_ID" ]; then
  ALB_SECURITY_GROUP_ID=$(aws ec2 create-security-group \
    --group-name "$ALB_SG_NAME" \
    --description "Allow inbound to the ALB on the app listener ports" \
    --vpc-id "$VPC_ID" \
    --query "GroupId" --output text --region "$AWS_REGION")

  aws ec2 authorize-security-group-ingress \
    --group-id "$ALB_SECURITY_GROUP_ID" \
    --protocol tcp --port "$UPLOADER_LISTENER_PORT" \
    --cidr 0.0.0.0/0 --region "$AWS_REGION" >/dev/null

  aws ec2 authorize-security-group-ingress \
    --group-id "$ALB_SECURITY_GROUP_ID" \
    --protocol tcp --port "$VIEWER_LISTENER_PORT" \
    --cidr 0.0.0.0/0 --region "$AWS_REGION" >/dev/null
else
  echo "ALB security group already exists, skipping."
fi

echo "== Tightening the app security group to only accept traffic from the ALB =="

aws ec2 revoke-security-group-ingress \
  --group-id "$APP_SECURITY_GROUP_ID" \
  --protocol tcp --port 3000 --cidr 0.0.0.0/0 \
  --region "$AWS_REGION" >/dev/null 2>&1 || true

aws ec2 authorize-security-group-ingress \
  --group-id "$APP_SECURITY_GROUP_ID" \
  --protocol tcp --port 3000 \
  --source-group "$ALB_SECURITY_GROUP_ID" \
  --region "$AWS_REGION" >/dev/null 2>&1 || true
echo "== Target groups =="

UPLOADER_TG_ARN=$(aws elbv2 describe-target-groups \
  --names "$UPLOADER_TG_NAME" \
  --region "$AWS_REGION" \
  --query "TargetGroups[0].TargetGroupArn" \
  --output text 2>/dev/null || true)

if [ "$UPLOADER_TG_ARN" = "None" ] || [ -z "$UPLOADER_TG_ARN" ]; then
  UPLOADER_TG_ARN=$(aws elbv2 create-target-group \
    --name "$UPLOADER_TG_NAME" \
    --protocol HTTP --port 3000 \
    --vpc-id "$VPC_ID" \
    --target-type instance \
    --health-check-protocol HTTP \
    --health-check-path / \
    --health-check-interval-seconds 10 \
    --health-check-timeout-seconds 5 \
    --healthy-threshold-count 2 \
    --unhealthy-threshold-count 2 \
    --region "$AWS_REGION" \
    --query "TargetGroups[0].TargetGroupArn" \
    --output text)
else
  echo "Target group $UPLOADER_TG_NAME already exists, skipping."
fi

VIEWER_TG_ARN=$(aws elbv2 describe-target-groups \
  --names "$VIEWER_TG_NAME" \
  --region "$AWS_REGION" \
  --query "TargetGroups[0].TargetGroupArn" \
  --output text 2>/dev/null || true)

if [ "$VIEWER_TG_ARN" = "None" ] || [ -z "$VIEWER_TG_ARN" ]; then
  VIEWER_TG_ARN=$(aws elbv2 create-target-group \
    --name "$VIEWER_TG_NAME" \
    --protocol HTTP --port 3000 \
    --vpc-id "$VPC_ID" \
    --target-type instance \
    --health-check-protocol HTTP \
    --health-check-path / \
    --health-check-interval-seconds 10 \
    --health-check-timeout-seconds 5 \
    --healthy-threshold-count 2 \
    --unhealthy-threshold-count 2 \
    --region "$AWS_REGION" \
    --query "TargetGroups[0].TargetGroupArn" \
    --output text)
else
  echo "Target group $VIEWER_TG_NAME already exists, skipping."
fi
echo "== Application Load Balancer =="

ALB_ARN=$(aws elbv2 describe-load-balancers \
  --names "$ALB_NAME" \
  --region "$AWS_REGION" \
  --query "LoadBalancers[0].LoadBalancerArn" \
  --output text 2>/dev/null || true)

if [ "$ALB_ARN" = "None" ] || [ -z "$ALB_ARN" ]; then
  ALB_ARN=$(aws elbv2 create-load-balancer \
    --name "$ALB_NAME" \
    --subnets "$SUBNET_A" "$SUBNET_B" \
    --security-groups "$ALB_SECURITY_GROUP_ID" \
    --scheme internet-facing \
    --type application \
    --region "$AWS_REGION" \
    --query "LoadBalancers[0].LoadBalancerArn" \
    --output text)

  echo "Waiting for the ALB to become active..."

  aws elbv2 wait load-balancer-available \
    --load-balancer-arns "$ALB_ARN" \
    --region "$AWS_REGION"
else
  echo "Load balancer $ALB_NAME already exists, skipping."
fi

echo "== Listeners =="

EXISTING_PORTS=$(aws elbv2 describe-listeners \
  --load-balancer-arn "$ALB_ARN" \
  --region "$AWS_REGION" \
  --query "Listeners[].Port" \
  --output text 2>/dev/null || true)

if echo "$EXISTING_PORTS" | tr '\t' '\n' | grep -qx "$UPLOADER_LISTENER_PORT"; then
  echo "Listener on port $UPLOADER_LISTENER_PORT already exists, skipping."
else
  aws elbv2 create-listener \
    --load-balancer-arn "$ALB_ARN" \
    --protocol HTTP \
    --port "$UPLOADER_LISTENER_PORT" \
    --default-actions "Type=forward,TargetGroupArn=$UPLOADER_TG_ARN" \
    --region "$AWS_REGION" >/dev/null
fi

if echo "$EXISTING_PORTS" | tr '\t' '\n' | grep -qx "$VIEWER_LISTENER_PORT"; then
  echo "Listener on port $VIEWER_LISTENER_PORT already exists, skipping."
else
  aws elbv2 create-listener \
    --load-balancer-arn "$ALB_ARN" \
    --protocol HTTP \
    --port "$VIEWER_LISTENER_PORT" \
    --default-actions "Type=forward,TargetGroupArn=$VIEWER_TG_ARN" \
    --region "$AWS_REGION" >/dev/null
fi

# FINAL PROJECT FIX: Chrome and Safari also apply the uploader's CSP (form-action 'self') to the redirect
# that follows the upload, and :8081 is a different origin from :8080, so the browser stopped there.
# Without changing app.js, the 8080 listener now also forwards /resume/* to the viewer, and the uploader
# redirects to that same port (VIEWER_REDIRECT_PORT in .env). The 8081 listener still works as before.
UPLOADER_LISTENER_ARN=$(aws elbv2 describe-listeners \
  --load-balancer-arn "$ALB_ARN" \
  --region "$AWS_REGION" \
  --query "Listeners[].[Port,ListenerArn]" \
  --output text | awk -v p="$UPLOADER_LISTENER_PORT" '$1 == p { print $2 }')

RESUME_RULE_ARN=$(aws elbv2 describe-rules \
  --listener-arn "$UPLOADER_LISTENER_ARN" \
  --region "$AWS_REGION" \
  --query "Rules[].[Priority,RuleArn]" \
  --output text | awk '$1 == "10" { print $2 }')

if [ -z "$RESUME_RULE_ARN" ]; then
  aws elbv2 create-rule \
    --listener-arn "$UPLOADER_LISTENER_ARN" \
    --priority 10 \
    --conditions "Field=path-pattern,Values=/resume/*" \
    --actions "Type=forward,TargetGroupArn=$VIEWER_TG_ARN" \
    --region "$AWS_REGION" >/dev/null
  echo "Listener rule added: port $UPLOADER_LISTENER_PORT, /resume/* goes to the viewer"
else
  echo "Listener rule for /resume/* already exists, skipping."
fi

ALB_DNS_NAME=$(aws elbv2 describe-load-balancers \
  --load-balancer-arns "$ALB_ARN" \
  --query "LoadBalancers[0].DNSName" \
  --output text \
  --region "$AWS_REGION")
echo "== Auto Scaling Groups (these launch the instances now, not run-instances) =="
# FINAL PROJECT: health check grace period 300 seconds (was 120), because the first boot
# now installs Node.js 22 and more npm packages before the app can answer health checks.

EXISTING_UPLOADER_ASG=$(aws autoscaling describe-auto-scaling-groups \
  --auto-scaling-group-names "$UPLOADER_ASG_NAME" \
  --region "$AWS_REGION" \
  --query "AutoScalingGroups[0].AutoScalingGroupName" \
  --output text 2>/dev/null || true)

if [ "$EXISTING_UPLOADER_ASG" = "None" ] || [ -z "$EXISTING_UPLOADER_ASG" ]; then
  aws autoscaling create-auto-scaling-group \
    --auto-scaling-group-name "$UPLOADER_ASG_NAME" \
    --launch-template "LaunchTemplateName=$UPLOADER_LT_NAME,Version=\$Latest" \
    --min-size 1 \
    --max-size 1 \
    --desired-capacity 1 \
    --vpc-zone-identifier "$SUBNET_A,$SUBNET_B" \
    --target-group-arns "$UPLOADER_TG_ARN" \
    --health-check-type ELB \
    --health-check-grace-period 300 \
    --tags "ResourceId=$UPLOADER_ASG_NAME,ResourceType=auto-scaling-group,Key=Name,Value=uploader-app,PropagateAtLaunch=true" \
    --region "$AWS_REGION"
else
  echo "Auto Scaling Group $UPLOADER_ASG_NAME already exists, skipping."
fi

EXISTING_VIEWER_ASG=$(aws autoscaling describe-auto-scaling-groups \
  --auto-scaling-group-names "$VIEWER_ASG_NAME" \
  --region "$AWS_REGION" \
  --query "AutoScalingGroups[0].AutoScalingGroupName" \
  --output text 2>/dev/null || true)

if [ "$EXISTING_VIEWER_ASG" = "None" ] || [ -z "$EXISTING_VIEWER_ASG" ]; then
  aws autoscaling create-auto-scaling-group \
    --auto-scaling-group-name "$VIEWER_ASG_NAME" \
    --launch-template "LaunchTemplateName=$VIEWER_LT_NAME,Version=\$Latest" \
    --min-size 1 \
    --max-size 1 \
    --desired-capacity 1 \
    --vpc-zone-identifier "$SUBNET_A,$SUBNET_B" \
    --target-group-arns "$VIEWER_TG_ARN" \
    --health-check-type ELB \
    --health-check-grace-period 300 \
    --tags "ResourceId=$VIEWER_ASG_NAME,ResourceType=auto-scaling-group,Key=Name,Value=viewer-app,PropagateAtLaunch=true" \
    --region "$AWS_REGION"
else
  echo "Auto Scaling Group $VIEWER_ASG_NAME already exists, skipping."
fi
cat > stack_outputs.env << EOF2
VPC_ID=$VPC_ID
SUBNET_A=$SUBNET_A
SUBNET_B=$SUBNET_B
ALB_SECURITY_GROUP_ID=$ALB_SECURITY_GROUP_ID
ALB_ARN=$ALB_ARN
ALB_DNS_NAME=$ALB_DNS_NAME
UPLOADER_TG_ARN=$UPLOADER_TG_ARN
VIEWER_TG_ARN=$VIEWER_TG_ARN
EOF2

echo "Done. ALB DNS name: $ALB_DNS_NAME"
echo "Uploader: http://$ALB_DNS_NAME:$UPLOADER_LISTENER_PORT/"
echo "Viewer:   http://$ALB_DNS_NAME:$VIEWER_LISTENER_PORT/"
echo "Give the target groups 1-2 minutes to report healthy — check with:"
echo " aws elbv2 describe-target-health --target-group-arn $UPLOADER_TG_ARN --region $AWS_REGION"
