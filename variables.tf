variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Prefix for naming resources"
  type        = string
  default     = "gh-runner-asg"
}

variable "github_pat_parameter_name" {
  description = "SSM Parameter Store path for the GitHub PAT"
  type        = string
  default     = "/github-runner/pat"
}

variable "github_owner" {
  description = "GitHub username or org"
  type        = string
  default     = "sumit-8305"
}

variable "github_repo" {
  description = "Repo the runners register against"
  type        = string
  default     = "github-runner-asg-matrix"
}

variable "instance_type" {
  description = "EC2 instance type for runners"
  type        = string
  default     = "t3.micro"
}

variable "key_name" {
  description = "EC2 key pair name for SSH debugging (optional)"
  type        = string
  default     = null
}