# Troubleshooting

This document captures the main issues encountered while building the self-hosted GitHub Actions runner fleet and the likely failure points to watch for.

## Known issues

### 1. Missing `libicu` during runner install/configuration

The GitHub Actions runner binary depends on .NET runtime libraries. On Amazon Linux 2023, the runner package may fail or `config.sh` may fail silently if `libicu` is not installed.

- Fix: install `libicu` before extracting and configuring the runner.
- In this repo, that is handled by:
  ```bash
dnf install -y jq tar gzip libicu
  ```

If you still see runner startup failures, verify that the package installation completed successfully and that the binary dependencies are present.

### 2. Stopping/uninstalling the runner before deregistering

The shutdown flow must stop and uninstall the local runner service before running `config.sh remove`.

If the runner process is still active, `config.sh remove` can fail because files are locked or the service still holds the runner state.

- Fix: stop the runner service first, uninstall it, then remove the runner configuration with the GitHub remove token.
- In this repo, the shutdown script explicitly does:
  ```bash
sudo ./svc.sh stop || true
sudo ./svc.sh uninstall || true
sudo -u ec2-user ./config.sh remove --token "$REMOVE_TOKEN"
  ```

## Additional likely problem areas

### IAM role / SSM access

The instance role must allow:

- `ssm:GetParameter` for the `/github-runner/pat` parameter
- `kms:Decrypt` if the parameter is encrypted with a customer-managed key
- `autoscaling:DescribeAutoScalingGroups` if the instance needs ASG discovery or status reporting

If the instance cannot fetch the PAT, runner registration will fail very early in boot.

### GitHub PAT scope or repository mismatch

The PAT used in SSM must have the correct repository-scoped permissions to create and remove runners.

If the repository name or owner is wrong in `runner-init.sh`, token exchange will fail even though the PAT itself is valid.

### IMDSv2 metadata token failures

The bootstrap script uses IMDSv2 to fetch the instance ID:

```bash
TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/instance-id)
```

If IMDS is restricted or blocked, this will fail and the runner will not be labeled correctly.

### AWS CLI availability

The user-data script assumes `aws` is available on the instance. If the CLI is missing or cannot find credentials from the instance profile, SSM lookups will fail.

### Network / shutdown ordering

The deregistration service relies on network connectivity during shutdown. If the network is torn down too early, the runner may not be removed cleanly.

The unit is ordered with `network-online.target`, but AWS shutdown ordering can still cause transient failures if the instance loses connectivity before the GitHub remove call completes.

### ALB / target group health checks

Even if the runner registers successfully, the EC2 instance must also pass ALB health checks to be considered healthy by the load balancer.

If health checks fail, the target may be marked unhealthy and traffic will not flow through the ALB as expected.

### Runner service start failures

If `./svc.sh install ec2-user` or `./svc.sh start` fails, the runner will not be available in GitHub.

Look at both the runner logs and the systemd service logs on the instance for the root cause.

## Debugging tips

- Check `/home/ec2-user/actions-runner/_diag` for runner logs
- Check `/var/log/github-deregister.log` after shutdown for deregistration problems
- Validate that the SSM parameter exists and is in the correct region
- Confirm the ALB target group and security groups allow traffic between the ALB and EC2 instances
- Verify the GitHub PAT has repository runner administration permissions
