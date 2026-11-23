variable "key_name" {
  description = "Name of the key pair in AWS."
  type        = string
}

variable "public_key" {
  description = "OpenSSH public key contents (ssh-ed25519 AAAA... or ssh-rsa AAAA...)."
  type        = string

  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) ", var.public_key))
    error_message = "public_key must be an OpenSSH public key (the .pub file), not a private key."
  }
}
