region        = "eu-central-1"
project       = "app"
instance_type = "t3.small"

# Pinned versions. Helm's checksum: https://get.helm.sh/helm-<version>-linux-amd64.tar.gz.sha256sum
k3s_version  = "v1.37.3+k3s1"
helm_version = "v3.20.0"
helm_sha256  = "dbb4c8fc8e19d159d1a63dda8db655f9ffa4aac1b9a6b188b34a40957119b286"

# Emailed when a server or the app is down (same address as the budget alerts in global).
alert_email = "siranushsargsyan769@gmail.com"
