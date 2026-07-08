#!/bin/bash
set -euo pipefail

GITHUB_OWNER="sumit-8305"
GITHUB_REPO="github-runner-asg-matrix"
SSM_PARAM_NAME="/github-runner/pat"
AWS_REGION="ap-south-1"

# Get instance ID via IMDSv2 — used as the unique runner label
TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/instance-id)

# Install dependencies (curl-minimal is already present on AL2023 — don't install curl, it conflicts)
# libicu is required by the .NET-based runner binary, or config.sh fails silently
dnf install -y jq tar gzip libicu

# Fetch the PAT from SSM Parameter Store
GH_PAT=$(aws ssm get-parameter \
  --name "$SSM_PARAM_NAME" \
  --with-decryption \
  --region "$AWS_REGION" \
  --query "Parameter.Value" \
  --output text)

# Get a short-lived registration token using the PAT
REG_TOKEN=$(curl -s -X POST \
  -H "Authorization: token $GH_PAT" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$GITHUB_OWNER/$GITHUB_REPO/actions/runners/registration-token" \
  | jq -r .token)

# Fetch latest runner version dynamically
RUNNER_VERSION=$(curl -s https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')

mkdir -p /home/ec2-user/actions-runner
cd /home/ec2-user/actions-runner

curl -o actions-runner.tar.gz -L \
  "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"

tar xzf actions-runner.tar.gz
chown -R ec2-user:ec2-user /home/ec2-user/actions-runner

# Configure the runner — labeled with the instance ID so the matrix workflow
# can target this exact instance later
sudo -u ec2-user ./config.sh \
  --url "https://github.com/$GITHUB_OWNER/$GITHUB_REPO" \
  --token "$REG_TOKEN" \
  --name "$INSTANCE_ID" \
  --labels "asg-runner,$INSTANCE_ID" \
  --unattended \
  --replace

# Install and start as a systemd service
./svc.sh install ec2-user
./svc.sh start

# --- Deregistration on shutdown ---

cat > /home/ec2-user/deregister-runner.sh << 'SCRIPT'
#!/bin/bash
# 1. Log everything so we can see what happens when the ASG kills the instance
exec > /var/log/github-deregister.log 2>&1
set -euo pipefail
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

echo "Shutdown signal received. Starting deregistration..."

# Fetch PAT
GH_PAT=$(aws ssm get-parameter --name "/github-runner/pat" --with-decryption --region "ap-south-1" --query "Parameter.Value" --output text)

# Get removal token
REMOVE_TOKEN=$(curl -s -X POST \
  -H "Authorization: token $GH_PAT" \
  -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/sumit-8305/github-runner-asg-matrix/actions/runners/remove-token" | jq -r .token)

cd /home/ec2-user/actions-runner

# 2. CRITICAL: Stop and Uninstall first!
# This releases file locks so 'remove' can actually delete the config
echo "Stopping and uninstalling runner service..."
sudo ./svc.sh stop || true
sudo ./svc.sh uninstall || true

echo "Removing runner configuration..."
sudo -u ec2-user ./config.sh remove --token "$REMOVE_TOKEN"

echo "Deregistration complete!"
SCRIPT

chmod +x /home/ec2-user/deregister-runner.sh

# 3. Systemd Unit File
cat > /etc/systemd/system/runner-deregister.service << 'UNIT'
[Unit]
Description=Deregister GitHub runner on shutdown
# Ensure we run BEFORE the network goes down
Requires=network-online.target
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/true
ExecStop=/home/ec2-user/deregister-runner.sh
# Give the process 45 seconds to finish talking to GitHub
TimeoutStopSec=45

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now runner-deregister.service


#installing nginx
dnf install -y nginx
cat > /usr/share/nginx/html/index.html << 'PAGE'
<!DOCTYPE html>
<html><body><h1>Instance booted, awaiting deployment</h1></body></html>
PAGE
systemctl enable nginx
systemctl start nginx