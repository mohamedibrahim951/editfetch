#!/bin/sh
set -e
if [ "$(id -u)" -ne 0 ]; then
  echo "Run this script as root, for example: curl -fsSL file:///home/mohamed/editfetch-repo/setup.sh | sudo sh"
  exit 1
fi
cp /home/mohamed/editfetch-repo/editfetch-archive-keyring.gpg /usr/share/keyrings/editfetch-archive-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/editfetch-archive-keyring.gpg] file:///home/mohamed/editfetch-repo stable main' | tee /etc/apt/sources.list.d/editfetch.list > /dev/null
apt update
apt install editfetch
