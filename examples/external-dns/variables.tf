variable "region" {
  type    = string
  default = "us-east-1"
}

variable "domain_names" {
  type    = list(string)
  default = ["www.example.com"]
}
