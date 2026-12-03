**ITMO 444 Final Project: Resume Builder**

Sangwon Park, A20498938

![](assets/L9-1.png)

The Gemini key is saved in SSM as a SecureString, and it is gone from my shell.

![](assets/L9-2.png)

My email subscription before I clicked Confirm: PendingConfirmation.

![](assets/L9-3.png)

After I clicked Confirm, the subscription has a real ARN.

![](assets/L9-4.png)

Only B5 message 1 arrived. Messages 2 and 3 were filtered out.

![](assets/L9-5.png)

Uploader unit tests: 13 passed.

![](assets/L9-6.png)

Viewer unit tests: 13 passed.

![](assets/L9-7.png)

I broke the viewer code on purpose, and 2 tests failed.

![](assets/L9-8.png)

The create script ran. The user-data files are 10282 and 7680 bytes, under the 16 KB limit.

![](assets/L9-9.png)

The two IAM policies and the S3 lifecycle rule, read back with the CLI.

![](assets/L9-10.png)

Both target groups are healthy.

![](assets/L9-11.png)

The uploader page in the browser.

![](assets/L9-12.png)

Test 1: after the upload, the resume page opens by itself.

![](assets/L9-13.png)

Test 2: the downloaded .docx in Word. It is one page.

![](assets/L9-14.png)

Test 4: the first Send asks me to confirm my email.

![](assets/L9-15.png)

Test 5: the email with the download link.

![](assets/L9-16.png)

Test 6: the link also works in a private window.

![](assets/L9-17.png)

F2: with no SSM permission, the uploader log shows an access error.

![](assets/L9-18.png)

F2: with a wrong key, the uploader log shows status 400 from Gemini.

![](assets/L9-19.png)

Part G: the new viewer is healthy, and the resume page loads again.

![](assets/L9-20.png)

My final_project folder.

![](assets/L9-21.png)

Cleanup: no topics, parameters, load balancers or Auto Scaling Groups are left.

![](assets/L9-t1.png)

Troubleshooting: Chrome blocked the redirect because of the CSP rule form-action 'self'.

**Answers**

**Change list (E1)**

Line numbers are from the lab04 script.

1. E2, after line 4: get the account id for the SSM ARN.
2. E4, after line 14: an S3 rule deletes resumes/ after 1 day. It is in the create script because the delete script removes the bucket.
3. E2, lines 22 and 28-32: the uploader can only write resumes/\* and read the Gemini key.
4. E2, lines 47 and 53-58: the viewer can only read resumes/\* and use 3 SNS actions on my topic. No ListBucket.
5. E3a, lines 76-79 and 116-117: read the apps from uploader-app/ and viewer-app/, and gzip app.js before base64.
6. Lines 84 and 122: install Node.js 22, because the AWS SDK no longer supports Node.js 18.
7. E3a, lines 86 and 124: on the instance, decode base64, then gunzip.
8. E3b, after line 99: the uploader gets VIEWER_PORT, GEMINI_KEY_PARAM and GEMINI_MODEL from .env.
9. E3b, after line 137: the viewer gets SNS_TOPIC_ARN from .env.
10. E3c, after line 151: print both user-data sizes, and stop if one is too big.
11. Lines 412 and 435: health check grace period of 300 seconds instead of 120.
12. Fix: Chrome blocked the redirect from port 8080 to 8081 because of form-action 'self'. An ALB rule now sends /resume/\* on port 8080 to the viewer, and the uploader redirects to port 8080, set by VIEWER_REDIRECT_PORT=8080. The code in app.js is not changed.

**IAM actions and code (E2)**

Uploader: s3:PutObject on arn:aws:s3:::itmo-444-544-spark100-fileshare/resumes/\*. Code: uploader-app/app.js lines 332 and 334.

Uploader: ssm:GetParameter on arn:aws:ssm:us-east-2:XXXXXXXXXXXX:parameter/itmo-444/gemini-api-key. Code: uploader-app/app.js line 94.

Viewer: s3:GetObject on arn:aws:s3:::itmo-444-544-spark100-fileshare/resumes/\*. Code: viewer-app/app.js lines 160 and 167.

Viewer: sns:ListSubscriptionsByTopic on arn:aws:sns:us-east-2:XXXXXXXXXXXX:resume-mailer-spark100. Code: viewer-app/app.js line 123.

Viewer: sns:Subscribe on the same topic. Code: viewer-app/app.js line 135.

Viewer: sns:Publish on the same topic. Code: viewer-app/app.js line 142.

**B4**

**What is the sender address?**

AWS Notifications, no-reply@&#8203;sns.amazonaws.com

**What would happen if you published a message to a topic that has no confirmed subscribers?**

Publish still works and returns a MessageId, but nobody gets the message. SNS does not keep it.

**B5**

Message 1, recipient = my address: should arrive, and it arrived.

Message 2, recipient = another address: should not arrive, and it did not arrive.

Message 3, no attribute: should not arrive, and it did not arrive.

I set the filter in the Subscribe call, because my IAM user cannot use SetSubscriptionAttributes.

**B6**

The 10-minute link opened the file. After 10 minutes it showed AccessDenied: "Request has expired".

**Test results**

**Test 3:** Nothing was made up. Gemini only changed some words.

**Test 6:** The link works without a login, so anyone with the link can download the file for 1 hour.

**Test 7:** Each inbox got only its own link.

**Test 8:** Each bad file showed a clear error, and Gemini was not called.

**Test 9:** The resume was normal. There was no poem.

**Test 10:** No pop-up appeared.

**Test 11:** not-an-email was refused. An address with capital letters worked and was shown in lowercase.

**Test 12:** The page said "That resume does not exist or has expired."

**F2**

**No SSM permission:** The user saw "The AI service could not be reached." The log showed an access error for ssm:GetParameter.

**No SNS permission:** The user saw "The email could not be sent." The log showed AuthorizationError for SNS:Publish.

**Wrong key:** The user saw "The AI service could not be reached." The log showed status 400.

I put everything back after each test. The logs have no resume text.

**Part G**

**What would have happened if the uploader had kept the finished resume in a variable in memory and the viewer had asked the uploader for it?**

The resume would be lost when that instance died or was replaced. The link still works only because the resume is in S3.

**Short answers**

**1. SNS cannot attach files. Explain how the project delivers the .docx anyway, and the security trade-off of that design.**

The .docx stays in S3, and the email only has a link to it. Anyone with the link can download the file for 1 hour. The link is short-lived, the id is random, and S3 deletes the file after 1 day.

**2. Explain the filter policy. What would go wrong if two users shared the topic without it?**

Each subscription only accepts messages with its own email as the recipient. Without filters, everyone would get everyone's links.

**3. Why does the code store results in S3 instead of keeping them in memory? Connect your answer to the Auto Scaling Group.**

The Auto Scaling Group can replace an instance at any time, and a new instance starts with empty memory. S3 keeps the data safe outside the instances.

**4. Why is the Gemini key in SSM and not in user-data? Who can read it, and who can not?**

Anyone who can see the launch template could read user-data. In SSM the key is encrypted, and only the uploader role and the account admins can read it. The viewer cannot.

**5. The prompt tells Gemini to use only facts from the resume, and the code checks the answer too. Why are both needed? Describe one thing the code check catches that the prompt cannot guarantee.**

Gemini can still make mistakes, so the code checks every answer. For example, it only bolds key words that are really in the job description.

**6. The viewer role has no s3:ListBucket. What does the user see when they open a resume id that does not exist, and why is that better than granting the permission?**

The user sees "That resume does not exist or has expired." Without ListBucket, nobody can use the viewer to list every resume id.

**7. Name two ways someone could abuse this site if it were left on the public internet, and one control in the code and one change to your deployment that would reduce each.**

A bot could use up my Gemini quota. The code allows 10 resumes per hour per visitor, and I could add AWS WAF rate limits. Someone could make SNS email strangers. The code allows 6 emails per hour per visitor, and I could add a login or a CAPTCHA.

**Tests and SLA**

The unit tests from the handout use fake S3, SNS and Gemini. So I also tested the live stack from my laptop. The test scripts and their saved output are in the [final_project](final_project) folder.

**Unit tests**

Both apps: 13 passed, in the screenshots above. When I broke the viewer code on purpose, 2 tests failed.

**Integration test**

[integration_test.sh](final_project/integration_test.sh) runs against the live load balancer and follows the same path as a user. Each run builds one resume, so it uses one Gemini call.

| Check | What it shows |
|---|---|
| 1 | The uploader page loads, with the CSP rule form-action 'self' |
| 2 | The viewer answers on port 8081 |
| 3 | A file over 100 KB is refused before Gemini is called |
| 4 | An upload builds a resume and redirects to the same port, 8080 |
| 5 | The resume page opens through the port 8080 rule and is read from S3 |
| 6 | The same resume opens on the viewer port, 8081 |
| 7 | The download is a signed S3 link that expires in 300 seconds, and the file is a real .docx |
| 8 | An invalid email address is refused before SNS is called |
| 9 | An unknown resume id shows a not found page |

Result: 9 of 9 checks passed, and one full resume took 9 seconds. The output is in [integration_test_result.txt](final_project/integration_test_result.txt).

**SLI test**

SLI: how long one page request takes, measured from my laptop, network time included.

SLO: 95 percent of requests finish within 120 ms, and every request returns 200.

[sli_test.sh](final_project/sli_test.sh) sends 50 requests to each page, one after another.

| Page | OK | p50 | p95 | Within 120 ms | SLO |
|---|---|---|---|---|---|
| Uploader page | 50 of 50 | 27 ms | 32 ms | 98% | Met |
| Resume page, read from S3 | 50 of 50 | 54 ms | 72 ms | 98% | Met |

The output is in [sli_test_result.txt](final_project/sli_test_result.txt). Building a resume is not part of this SLO, because it waits for Gemini.

**SLA**

One full transaction means: the user uploads two files, Gemini writes the resume, the uploader saves it to S3, and the resume page opens.

- Target: within 30 seconds. The upload page itself tells the user that it usually takes 10 to 30 seconds.
- Measured: 9 seconds, in check 4 of the integration test.
- Limit: the uploader stops waiting for Gemini after 45 seconds, set at lines 20 and 100 of uploader-app/app.js. The load balancer's idle timeout is 60 seconds, so the user always gets a clear message instead of a gateway error.

The services in that path promise uptime, not speed:

| Service | What I use | SLA |
|---|---|---|
| Elastic Load Balancing | One ALB in two Availability Zones | 99.99% |
| Amazon EC2 | One instance per tier, so the instance-level SLA applies | 99.5% for each instance |
| Amazon S3 | S3 Standard | 99.9% |
| Amazon SNS | Email through one topic | 99.9% |
| AWS Systems Manager | A standard parameter that holds the Gemini key | None. The SLA covers only priced features, and standard parameters are free. |
| Gemini | A free key from Google AI Studio | None found for the free tier. Gemini on Google Cloud promises 99.5%, or 95% for some models. |

For the parts that have a number, I multiply the load balancer, the two instances, Gemini on Google Cloud, S3 and SNS:

99.99% × 99.5% × 99.5% × 99.5% × 99.9% × 99.9% = about 98.3%

That allows about 12 hours of downtime in a 30 day month. It is a best case, because my free Gemini key and my free SSM parameter have no SLA at all. My weakest link is one instance per tier. With two instances in two Availability Zones, EC2 would be covered by the 99.99% region-level SLA, and the total would rise to about 99.3%.

Sources: [Elastic Load Balancing SLA](https://aws.amazon.com/elasticloadbalancing/sla/), [Amazon Compute SLA](https://aws.amazon.com/ec2-sla/), [Amazon S3 SLA](https://aws.amazon.com/s3/sla/), [Amazon Messaging SLA for SNS](https://aws.amazon.com/messaging/sla/), [AWS Systems Manager SLA](https://aws.amazon.com/systems-manager/sla/), [Systems Manager pricing](https://aws.amazon.com/systems-manager/pricing/), [Gemini on Google Cloud SLA](https://cloud.google.com/vertex-ai/generative-ai/sla)
