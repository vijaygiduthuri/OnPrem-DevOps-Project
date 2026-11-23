# Registers YOUR existing public key with AWS. The private key never leaves your
# laptop and is never in Terraform state.
resource "aws_key_pair" "this" {
  key_name   = var.key_name
  public_key = var.public_key

  tags = { Name = var.key_name }
}
