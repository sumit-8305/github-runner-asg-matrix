resource "aws_iam_role" "runner_instance_role" {
  name = "${var.project_name}-instance-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "ssm_read_pat" {
  name = "${var.project_name}-ssm-read-pat"
  role = aws_iam_role.runner_instance_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = "arn:aws:ssm:${var.aws_region}:*:parameter${var.github_pat_parameter_name}"
      },
      {
        # Needed to decrypt the SecureString (uses the default aws/ssm KMS key)
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "runner_instance_profile" {
  name = "${var.project_name}-instance-profile"
  role = aws_iam_role.runner_instance_role.name
}