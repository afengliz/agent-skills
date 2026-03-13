#!/usr/bin/env bash
set -euo pipefail
if [ "${DEVJUMP_DEBUG:-}" = "1" ]; then
  set -x
fi

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <target_host>" >&2
  exit 2
fi

target_host="$1"
kube_config="$HOME/.kube/config"
if [ ! -f "$kube_config" ]; then
  echo "Kubeconfig not found: $kube_config" >&2
  exit 1
fi

tmp_file="/tmp/kcfg_${target_host}_$$.txt"

export TARGET_HOST="$target_host"
export KCFG_OUT="$tmp_file"

tmp_expect="$(mktemp /tmp/devjump_expect_XXXXXX)"
trap 'rm -f "$tmp_expect" "$tmp_file"' EXIT

cat > "$tmp_expect" <<'EXPECT_EOF'
#!/usr/bin/expect -f
set timeout -1

set target_host $env(TARGET_HOST)
set output_file $env(KCFG_OUT)

send_user "Password: "
stty -echo
expect_user -re "(.*)\n"
stty echo
send_user "\n"
set password $expect_out(1,string)

set otp ""
if {[catch {exec keyden devcmdb} otp_out]} {
  send_user "keyden not found or failed, please input OTP: "
  expect_user -re "(.*)\n"
  set otp [string trim $expect_out(1,string)]
} else {
  set otp [string trim $otp_out]
  if {$otp eq ""} {
    send_user "keyden returned empty OTP, please input OTP: "
    expect_user -re "(.*)\n"
    set otp [string trim $expect_out(1,string)]
  }
}

log_file -noappend $output_file
spawn env -u ALL_PROXY -u all_proxy -u HTTP_PROXY -u http_proxy -u HTTPS_PROXY -u https_proxy ssh devjump

set sent_target 0
set stage 0
set done 0

while {!$done} {
  expect {
    -re {(?i)password:} {
      send "$password\r"
      exp_continue
    }
    -re {Connection closed by .* port 7890} {
      send_error "SSH connection closed by local proxy on 127.0.0.1:7890. Check proxy settings or SSH ProxyCommand.\n"
      exit 3
    }
    -re {Could not resolve hostname} {
      send_error "SSH failed: host 'devjump' not resolved. Please check ~/.ssh/config Host devjump.\n"
      exit 4
    }
    -re {(?i)otp|verification code|one[- ]time password|auth code} {
      send "$otp\r"
      exp_continue
    }
    -re {JumpServer} {
      if {$sent_target == 0} {
        send "$target_host\r"
        set sent_target 1
        exp_continue
      }
      if {$stage >= 2} {
        send "q\r"
        exp_continue
      }
    }
    -re {输入 部分IP} {
      if {$sent_target == 0} {
        send "$target_host\r"
        set sent_target 1
        exp_continue
      }
      if {$stage >= 2} {
        send "q\r"
        exp_continue
      }
    }
    -re {输入 / \+ IP} {
      if {$sent_target == 0} {
        send "$target_host\r"
        set sent_target 1
        exp_continue
      }
      if {$stage >= 2} {
        send "q\r"
        exp_continue
      }
    }
    -re {Opt>} {
      if {$stage >= 2} {
        send "q\r"
        exp_continue
      }
    }
    -re {\\[Host\\]>} {
      if {$stage >= 2} {
        send "q\r"
        exp_continue
      }
    }
    -re {[$#] $} {
      if {$sent_target == 0} {
        send "$target_host\r"
        set sent_target 1
        exp_continue
      }
      if {$stage == 0} {
        send "./sync_image_decoded.sh img.ones.pro/dev/telepresenceio/tel2:2.25.2 localhost:5000/ones/telepresenceio/tel2:2.25.2\r"
        set stage 1
        exp_continue
      }
      if {$stage == 1} {
        send "nohup kubectl proxy --port=8080 --address=0.0.0.0 --accept-hosts='^.*$' --disable-filter=true &\r"
        send "echo __KCFG_BEGIN__\r"
        send "kubectl config view --raw\r"
        send "echo __KCFG_END__; exit\r"
        set stage 2
        exp_continue
      }
    }
    eof {
      set done 1
    }
    -re {__KCFG_END__} {
      set done 1
    }
  }
}

log_file
catch {close}
EXPECT_EOF

expect -f "$tmp_expect"

python3 <<'PY'
import os
import re
import sys
from datetime import datetime
from pathlib import Path

target_host = os.environ["TARGET_HOST"]
kube_config = Path(os.environ["HOME"]) / ".kube" / "config"
raw_path = Path(os.environ["KCFG_OUT"])
debug = os.environ.get("DEVJUMP_DEBUG") == "1"

text = raw_path.read_text(errors="replace")

m = re.search(r"__KCFG_BEGIN__\r?\n(.*)__KCFG_END__", text, re.S)
if not m:
    print("Failed to find kubeconfig output between markers.", file=sys.stderr)
    sys.exit(1)

kcfg = m.group(1)
cert_m = re.search(r"client-certificate-data:\s*(\S+)", kcfg)
key_m = re.search(r"client-key-data:\s*(\S+)", kcfg)
if not cert_m or not key_m:
    print("Failed to parse client-certificate-data or client-key-data from remote kubeconfig.", file=sys.stderr)
    sys.exit(1)

cert = cert_m.group(1)
key = key_m.group(1)

orig = kube_config.read_text(errors="replace")
if debug:
    orig_servers = re.findall(r"^\s*server:\s*(\S+)", orig, re.M)
    print(f"[debug] original server lines: {orig_servers}")

backup = kube_config.with_name(f"config.bak.{datetime.now().strftime('%Y%m%d%H%M%S')}")
backup.write_text(orig)

updated = orig

updated, n1 = re.subn(r"^(\s*client-certificate-data:\s*)(\S+)", r"\1" + cert, updated, count=1, flags=re.M)
updated, n2 = re.subn(r"^(\s*client-key-data:\s*)(\S+)", r"\1" + key, updated, count=1, flags=re.M)
server_value = f"https://{target_host}.k3s-dev.myones.net:6443"

updated, n3 = re.subn(r"^(\s*server:\s*).*$", r"\1" + server_value, updated, count=0, flags=re.M)
if n3 == 0:
    print("Failed to update server field in local kubeconfig.", file=sys.stderr)
    sys.exit(1)

if n1 != 1 or n2 != 1:
    print("Failed to update one or more fields in local kubeconfig.", file=sys.stderr)
    sys.exit(1)

kube_config.write_text(updated)
print(f"Updated {kube_config} (backup: {backup})")
print(f"Server set to: {server_value}")
if debug:
    new = kube_config.read_text(errors="replace")
    new_servers = re.findall(r"^\s*server:\s*(\S+)", new, re.M)
    print(f"[debug] updated server lines: {new_servers}")
    print(f"[debug] server lines replaced: {n3}")
PY

echo "Done. Updated kubeconfig for ${target_host}."

if ! command -v telepresence >/dev/null 2>&1; then
  echo "telepresence not found in PATH. Please install it first." >&2
  exit 1
fi

telepresence helm install \
  --set image.registry=localhost:5000/ones/telepresenceio \
  --set image.tag=2.25.2 \
  --set agent.image.registry=localhost:5000/ones/telepresenceio \
  --set agent.image.tag=2.25.2 \
  --set 'client.dns.includeSuffixes={.advanced-tidb-pd,.advanced-tidb-tikv,kafka-ha,kafka-ha-0.kafka-ha-headless}'

sleep 5

telepresence connect --namespace ones
