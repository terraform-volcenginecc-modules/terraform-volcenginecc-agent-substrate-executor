variable "region" {
  type = string
}

variable "instance_family" {
  type    = string
  default = "g4i"
}

variable "vcpu" {
  type = number
}
