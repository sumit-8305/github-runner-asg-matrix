# GitHub Runner ASG Matrix

A self-healing fleet of GitHub Actions self-hosted runners running on an AWS Auto Scaling Group behind an Application Load Balancer — with dynamic runner discovery used to fan out deployment jobs across every live instance via a GitHub Actions build matrix.


## The problem this solves

Standard GitHub Actions workflows either use GitHub's hosted runners (which can't reach into a private AWS environment) or a fixed, manually-maintained list of self-hosted runners. Neither works well when your infrastructure scales up and down — instances come and go, and a hardcoded runner list goes stale immediately.

This project makes the runner fleet **self-registering and self-cleaning**: every EC2 instance the Auto Scaling Group creates automatically registers itself as a GitHub Actions runner on boot, and automatically deregisters itself on shutdown — no manual step, no stale entries. A workflow can then discover exactly which instances are alive *right now* and run a job across all of them simultaneously.

## How it works

1. **ASG launches an EC2 instance** from a launch template (Amazon Linux 2023)
2. **User-data script runs on boot** — fetches a GitHub PAT from SSM Parameter Store (via an IAM role, no hardcoded credentials), requests a short-lived registration token from GitHub's API, and registers the instance as a self-hosted runner labeled with its own instance ID
3. **The same instance registers with the ALB's target group**, so it can also serve normal HTTP traffic
4. **A systemd unit hooks into the shutdown sequence** — when the instance is terminated (scale-in or manual), it automatically deregisters itself from GitHub before the OS powers off
5. **A GitHub Actions workflow discovers live instances** by querying the ASG directly (`describe-auto-scaling-groups`, filtered to `InService`), then uses `strategy: matrix` to run a deployment job on every instance in parallel — targeting each one specifically via its instance-ID runner label

See [`docs/architecture.md`](docs/architecture.md) for a more detailed breakdown of the two flows (traffic serving vs. runner lifecycle).

## Tech stack

- **AWS**: EC2, Auto Scaling Group, Application Load Balancer, IAM, SSM Parameter Store
- **GitHub Actions**: self-hosted runners, `workflow_dispatch`, dynamic build matrices
- **Linux**: systemd (custom shutdown hooks), Amazon Linux 2023, nginx
- **Scripting**: bash, AWS CLI, GitHub REST API

## Repository structure

```
├── user-data/
│   └── runner-init.sh       # Boot-time script: installs deps, registers runner, arms deregistration hook
├── .github/workflows/
│   ├── deploy-site.yml      # Manual deploy to a single runner
│   └── deploy-matrix.yml    # Dynamic matrix deploy to every live instance
└── docs/
    ├── architecture.md      # Detailed flow breakdown
    └── troubleshooting.md   # Real issues hit during development, and how they were fixed
    └── images/   # Contains images used in this github repository
```

## Setup

# AWS Infrastructure Flow: Self-Hosted GitHub Runner

This document outlines the step-by-step architectural flow and configuration for provisioning the self-hosted GitHub Actions runner environment on AWS.

![AWS runner architecture](docs/images/arch.png)

---

## 1. Store GitHub PAT in AWS Systems Manager (SSM)

First, retrieve a Personal Access Token (PAT) from GitHub with the necessary runner registration scopes. Store this securely in AWS Systems Manager (SSM) Parameter Store using the AWS CLI so the instances can pull it dynamically at boot.

```bash
aws ssm put-parameter \
  --name "/github-runner/pat" \
  --value "YOUR_GITHUB_PAT_HERE" \
  --type "SecureString" \
  --region "ap-south-1"
```

---

## 2. Application Load Balancer (ALB) Security Group

Create the external security group (`gh-runner-alb-sg`) attached to the load balancer to handle incoming web traffic.

- Inbound: Allow HTTP (Port 80) traffic from anywhere (`0.0.0.0/0`).

![ALB security group inbound](docs/images/alb_sg_inbound.png)

- Outbound: Allow all traffic to pass outward to the target instances.

![ALB security group inbound](docs/images/alb_sg_outbound.png)

---

## 3. EC2 Instance Security Group

Create the internal security group (`gh-runner-instance-sg`) for the actual EC2 runner nodes. This isolates the instances from the public internet.

- Inbound HTTP (Port 80): Strictly limited to traffic originating from the ALB Security Group.
- Inbound SSH (Port 22): Allowed for administrative access (`0.0.0.0/0`).

![EC2 instance security group](docs/images/ec2_sg_inbound.png)
- Outbound: Open to all traffic (`0.0.0.0/0`) so the runner can reach out to the GitHub API.

![EC2 instance security group](docs/images/ec2_sg_outbound.png)

---

## 4. IAM Role for SSM and Auto Scaling Access

Create an IAM Role (`gh-runner-instance-role`) that gives the EC2 instances the required permissions to configure themselves.
![EC2 IAM role permissions](docs/images/ec2_iam_external.png)

- Policy 1: Read SSM Parameters — allows the instance to decrypt and fetch the GitHub PAT from the Parameter Store.
![EC2 IAM role permissions](docs/images/ec2_iam_internal_ssm_read.png)
- Policy 2: Describe Auto Scaling Groups — allows the instance to query its own scaling lifecycle state.
![EC2 IAM role permissions](docs/images/ec2_iam_internal_autoscale.png)


---

## 5. EC2 Launch Template

Create the Launch Template (`gh-runner-lt`) that acts as the blueprint for all runner nodes. This ties together the network and security layers created in the previous steps.
![EC2 launch template sg](docs/images/ec2_launch_template_external.png)

- Network: Attach the `gh-runner-instance-sg` security group.
![EC2 launch template sg](docs/images/ec2_lt_sg.png)
- Identity: Attach the `gh-runner-instance-role` IAM profile.
![EC2 launch template sg](docs/images/ec2_lt_iam.png)
- User Data: Inject the bootstrap shell script that pulls the SSM parameter and registers the runner.


---

## 6. Target Group & Application Load Balancer Configuration

Set up the routing infrastructure to direct traffic to the runner nodes.

- Target Group (`gh-runner-tg`): Creates a pool for the EC2 instances, listening on HTTP (Port 80) to perform instance health checks.
![Target group configuration](docs/images/target_group_external.png)
- Application Load Balancer (`gh-runner-alb`): Internet-facing load balancer that listens for incoming connections and uses predefined rules to forward matched traffic to the Target Group.
![ALB configuration](docs/images/alb_external.png)
![ALB configuration](docs/images/alb_listener.png)


---

## 7. Auto Scaling Group (ASG)

Finally, tie the Launch Template and Target Group together using an Auto Scaling Group (`gh-runner-asg`).

- The ASG uses the blueprint from `gh-runner-lt` to spin up instances.
- As instances boot, they are automatically registered to `gh-runner-tg`, allowing the ALB to establish connections.

![Auto Scaling Group overview](docs/images/asg_external.png)

## Notable engineering decisions

- **Registration tokens over long-lived credentials**: the runner never sees the actual PAT — user-data exchanges it for a short-lived (1 hour) registration token, and the deregistration script separately exchanges it for a short-lived removal token
- **Deregistration via systemd, not a lifecycle hook + Lambda**: fewer moving parts for this scale of project, while still running automatically and reliably during any graceful shutdown, by explicitly ordering the service to stop before the network target goes down
- **AWS as the source of truth for the matrix, not GitHub**: the discovery job queries `describe-auto-scaling-groups` directly rather than asking GitHub which runners are online, avoiding any lag between an instance actually being alive and GitHub reflecting that

For a detailed log of real bugs hit and fixed during development (curl package conflicts, missing shared library dependencies, ASG/target-group attachment gaps, health-check death spirals), see [`docs/troubleshooting.md`](docs/troubleshooting.md).