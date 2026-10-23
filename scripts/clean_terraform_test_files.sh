# Find all .terraform directories and terraform.tfstate files and delete them
find . -type d -name ".terraform" -exec rm -rf {} +
find . -type f -name ".terraform.lock.hcl" -exec rm -f {} +
