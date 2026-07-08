# Architecture

This repository implements a self-healing AWS-hosted GitHub Actions runner fleet that automatically registers EC2 instances as GitHub self-hosted runners and deregisters them during shutdown. The goal is to support dynamic scaling with an Auto Scaling Group (ASG) while providing a consistent deployment surface via GitHub Actions.

![Architecture Diagram](docs/images/arch.png)

## Core components

- **EC2 Launch Template**: boots Amazon Linux 2023 instances with the runner bootstrap script in user data.
- **Auto Scaling Group**: maintains the runner fleet, scaling instances in and out as required.
- **Application Load Balancer (ALB)**: routes HTTP traffic to the healthy EC2 targets.
- **SSM Parameter Store**: stores the GitHub PAT securely as a `SecureString`.
- **IAM role**: granted to instances for SSM parameter retrieval and Auto Scaling information access.
- **GitHub Actions workflows**: discover live instances and run deployment jobs in parallel across the fleet.

## AWS bootstrap flow

1. An ASG launches an EC2 instance from the configured launch template.
2. On boot, the instance runs `user-data/runner-init.sh`.
3. The bootstrap script uses the IAM role to fetch the GitHub PAT from SSM Parameter Store.
4. The instance exchanges the PAT for a short-lived GitHub registration token.
5. The GitHub runner service is installed and configured with the instance ID as its runner label.
6. The instance registers itself as a target in the ALB target group.
7. A systemd service is installed so the instance can deregister cleanly from GitHub during shutdown.

## Runner lifecycle

### Startup

- The bootstrap process is responsible for:
  - installing runtime dependencies
  - retrieving secrets securely from SSM
  - registering with GitHub using a short-lived token
  - labeling the runner with its unique instance ID
  - joining the ALB target group for HTTP traffic

- After registration, the runner becomes available to GitHub Actions workflows that target the repo and the self-hosted runner labels.

### Shutdown

- The instance uses a systemd shutdown hook to run cleanup before the OS powers off.
- During termination, the instance:
  - obtains a short-lived GitHub removal token
  - deregisters itself from the repository’s self-hosted runner list
  - leaves the ALB target group, allowing traffic to drain cleanly

## Networking and security

### ALB security group

- Allows inbound HTTP traffic on port 80 from the public internet.
- Allows outbound traffic to reach registered instances.

### EC2 instance security group

- Allows inbound HTTP traffic on port 80 only from the ALB security group.
- Allows inbound SSH on port 22 for administration.
- Allows outbound traffic to the internet so instances can call GitHub APIs and retrieve SSM parameters.

## IAM permissions

The EC2 instance role is scoped to the permissions required for bootstrap and lifecycle checks:

- `ssm:GetParameter` for retrieving the GitHub PAT from Parameter Store.
- `kms:Decrypt` if the SecureString is encrypted with a customer-managed key.
- `autoscaling:DescribeAutoScalingGroups` so the instance can inspect its own scaling group state if needed.

## Load balancing and health checks

- The ALB forwards HTTP traffic to the ASG-managed targets on port 80.
- The target group performs health checks against the instances to verify they can serve traffic.
- This architecture keeps the runner fleet behind the ALB so it can also function as a normal web service cluster.

## GitHub Actions discovery

The repository uses GitHub Actions workflows that:

- query AWS Auto Scaling to enumerate live, `InService` EC2 instances in the ASG
- build a dynamic matrix of instance IDs or runner labels
- dispatch parallel deployment jobs to every live runner instance

This ensures the workflow always targets the current fleet and avoids stale runner entries.

## Design benefits

- **Self-registering runners**: instances bootstrap themselves and register automatically.
- **Self-cleaning lifecycle**: termination triggers deregistration, preventing stale GitHub runner entries.
- **AWS-native scaling**: the ASG handles capacity changes, while GitHub sees an up-to-date runner pool.
- **Secure secrets handling**: the GitHub PAT is never hardcoded on instances, and the runner only uses short-lived tokens.

## Visual diagram

The repository also includes an architecture diagram at `docs/images/arch.png` illustrating the relationship between GitHub, AWS infrastructure, and the runner fleet.