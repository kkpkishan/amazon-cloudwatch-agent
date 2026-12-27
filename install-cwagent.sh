#!/usr/bin/env bash
# Installs the CloudWatch agent and sends memory, disk and NVIDIA GPU metrics.
# Detects the Linux version and CPU type, so nothing needs to be commented out.
# GPU metrics are added only when nvidia-smi works on the server.
# Run as root: sudo bash install-cwagent.sh
set -euo pipefail

CONFIG=/tmp/cwconfig.json
CTL=/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl
BASE_URL=https://s3.amazonaws.com/amazoncloudwatch-agent

if [ "$(id -u)" -ne 0 ]; then
	echo "Please run as root: sudo bash $0" >&2
	exit 1
fi

# ---------- Detect CPU type and Linux version ----------
case "$(uname -m)" in
	x86_64) ARCH=amd64 ;;
	aarch64 | arm64) ARCH=arm64 ;;
	*) echo "Unsupported CPU type: $(uname -m)" >&2; exit 1 ;;
esac

OS_ID=$(. /etc/os-release && echo "$ID")
case "$OS_ID" in
	ubuntu) OS_DIR=ubuntu; PKG=deb ;;
	debian) OS_DIR=debian; PKG=deb ;;
	amzn) OS_DIR=amazon_linux; PKG=rpm ;;
	rhel | centos | rocky | almalinux) OS_DIR=redhat; PKG=rpm ;;
	sles | suse) OS_DIR=suse; PKG=rpm ;;
	*) echo "Unsupported Linux version: $OS_ID" >&2; exit 1 ;;
esac

# ---------- Download and install ----------
URL="$BASE_URL/$OS_DIR/$ARCH/latest/amazon-cloudwatch-agent.$PKG"
echo "Downloading $URL"
if command -v curl >/dev/null 2>&1; then
	curl -fsSL -o "/tmp/cwagent.$PKG" "$URL"
else
	wget -q -O "/tmp/cwagent.$PKG" "$URL"
fi

if [ "$PKG" = deb ]; then
	dpkg -i -E /tmp/cwagent.deb
else
	# rpm returns an error if this version is already installed, which is fine
	rpm -U /tmp/cwagent.rpm || rpm -q amazon-cloudwatch-agent
fi

# ---------- Write the agent config ----------
cat > "$CONFIG" <<"EOL"
{
	"agent": {
		"metrics_collection_interval": 60,
		"run_as_user": "root"
	},
	"metrics": {
		"aggregation_dimensions": [
			[
				"InstanceId"
			]
		],
		"append_dimensions": {
			"AutoScalingGroupName": "${aws:AutoScalingGroupName}",
			"ImageId": "${aws:ImageId}",
			"InstanceId": "${aws:InstanceId}",
			"InstanceType": "${aws:InstanceType}"
		},
		"metrics_collected": {
EOL

if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
	echo "NVIDIA GPU found: adding GPU metrics"
	cat >> "$CONFIG" <<"EOL"
			"nvidia_gpu": {
				"measurement": [
					"utilization_gpu",
					"utilization_memory",
					"memory_used",
					"memory_total",
					"temperature_gpu",
					"power_draw"
				],
				"metrics_collection_interval": 60
			},
EOL
else
	echo "No working NVIDIA GPU found: memory and disk metrics only"
fi

cat >> "$CONFIG" <<"EOL"
			"disk": {
				"measurement": [
					"used_percent"
				],
				"metrics_collection_interval": 60,
				"resources": [
					"/"
				]
			},
			"mem": {
				"measurement": [
					"mem_used_percent"
				],
				"metrics_collection_interval": 60
			}
		}
	}
}
EOL

# ---------- Start the agent ----------
echo "Configuring CloudWatch agent with file $CONFIG:"
cat "$CONFIG"
echo "Starting CloudWatch agent"
"$CTL" -a fetch-config -m ec2 -c "file:$CONFIG" -s
"$CTL" -a status
