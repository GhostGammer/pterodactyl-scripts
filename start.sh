#!/bin/bash

# System Configuration
user_passwd="$(echo "$HOSTNAME" | sed 's+-.*++g')"
debug=false
proot="https://proot.gitlab.io/proot/bin/proot"
alpine_hostname="lemem"

# Use a legally obtained, direct-download QCOW2 image URL here or define
# WINDOWS_IMAGE_URL as a Pterodactyl Egg variable.
# Alternatively upload the image manually to:
# home/container/windows11.qcow2
WINDOWS_IMAGE_URL="${WINDOWS_IMAGE_URL:-}"
WINDOWS_ISO_URL="${WINDOWS_ISO_URL:-}"
VM_DISK_SIZE_GB="${VM_DISK_SIZE_GB:-80}"
DETACH_WINDOWS_ISO="${DETACH_WINDOWS_ISO:-false}"
# Auto-detect architecture
get_arch() {
  case "$(uname -m)" in
    x86_64) echo "x86_64" ;;
    aarch64) echo "aarch64" ;;
    *) echo "Unsupported architecture: $(uname -m)"; exit 1 ;;
  esac
}

# Get latest Alpine version for detected architecture
get_latest_alpine_version() {
  curl -s "https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/$(get_arch)/" | \
    grep -oP 'alpine-minirootfs-\K[0-9]+\.[0-9]+\.[0-9]+(?=-'"$(get_arch)"')' | \
    sort -V | tail -n1
}

arch="$(get_arch)"
alpine_version="$(get_latest_alpine_version)"
mirror_alpine="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/$arch/alpine-minirootfs-$alpine_version-$arch.tar.gz"

# if on pterodactyl, set install path accordingly
if "$debug"; then 
  install_path="$HOME/alpine_subsystem"
elif [ -n "$SERVER_PORT" ]; then 
  install_path="$HOME/"
else
  install_path="./testing-arena"
fi

d.stat() { echo -ne "\033[1;37m==> \033[1;34m$@\033[0m\n"; }
die() {
  echo -ne "\n\033[41m               \033[1;37mA FATAL ERROR HAS OCCURED               \033[0m\n"
  sleep 5
  exit 1
}

# <dbgsym:bootstrap>
check_link="curl --output /dev/null --silent --head --fail"
bootstrap_system() {

  _CHECKPOINT=$PWD

  d.stat "Initializing the Alpine rootfs image..."
  curl -L "$mirror_alpine" -o a.tar.gz && tar -xf a.tar.gz || die
  rm -rf a.tar.gz

  d.stat "Downloading a Docker Daemon..."
  curl -L "$proot" -o alpine || die
  chmod +x alpine

  d.stat "Bootstrapping system..."
  touch etc/{passwd,shadow,groups}

  # coppy files
  cp /etc/resolv.conf "$install_path/etc/resolv.conf" -v
  cp /etc/hosts "$install_path/etc/hosts" -v
  cp /etc/localtime "$install_path/etc/localtime" -v
  cp /etc/passwd "$install_path"/etc/passwd -v
  cp /etc/group "$install_path"/etc/group -v
  cp /etc/nsswitch.conf "$install_path"/etc/nsswitch.conf -v
  mkdir -p "$install_path/home/container/shared"
  echo "$alpine_hostname" >"$install_path"/etc/hostname

  d.stat "Downloading will took 5-15 minutes.."
./alpine -r . -b /dev -b /sys -b /proc -b /tmp \
  --kill-on-exit -w /home/container /bin/sh -c "apk update && apk add bash xorg-server git virtiofsd python3 virtiofsd py3-pip py3-numpy \
    xinit xvfb fakeroot qemu qemu-img qemu-system-x86_64 swtpm ovmf \
  virtualgl mesa-dri-gallium \
  --repository=https://dl-cdn.alpinelinux.org/alpine/edge/testing \
  --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community \
  --repository=https://dl-cdn.alpinelinux.org/alpine/edge/main; \
  git clone https://github.com/h3l2f/noVNC1 && \
  cd noVNC1 && \
  ln -s /usr/bin/fakeroot /usr/bin/sudo && \
  pip install websockify --break-system-packages" || die

  prepare_vm_files || die

cat >"$install_path/home/container/.bashrc" <<EOF
    echo " 🛑 wm shutdown or exiting error try exit or restart "

EOF

}
# </dbgsym:bootstrap>
DOCKER_RUN="env - \
  HOME=$install_path/home/container $install_path/alpine --kill-on-exit -r $install_path -b /dev -b /proc -b /sys -b /tmp \
  -b $install_path:$install_path -w $install_path/home/container /bin/bash -c"

prepare_vm_files() {
  vm_dir="$install_path/home/container"
  image_path="$vm_dir/windows11.qcow2"
  image_temp="$image_path.part"
  iso_path="$vm_dir/windows11.iso"
  iso_temp="$iso_path.part"

  mkdir -p "$vm_dir/shared"

  # Prefer an already prepared QCOW2 image.
  if [ ! -s "$image_path" ] && [ -n "$WINDOWS_IMAGE_URL" ]; then
    d.stat "Downloading the prepared Windows QCOW2 image..."
    rm -f "$image_temp"
    curl --fail --location --retry 3 --retry-delay 5 \
      "$WINDOWS_IMAGE_URL" -o "$image_temp" || {
        rm -f "$image_temp"
        return 1
      }
    [ -s "$image_temp" ] || {
      echo "ERROR: The downloaded QCOW2 image is empty."
      rm -f "$image_temp"
      return 1
    }
    mv "$image_temp" "$image_path"
  fi

  # Download an installation ISO only when requested and not already uploaded.
  if [ ! -s "$iso_path" ] && [ -n "$WINDOWS_ISO_URL" ]; then
    d.stat "Downloading the Windows installation ISO..."
    rm -f "$iso_temp"
    curl --fail --location --retry 3 --retry-delay 5 \
      "$WINDOWS_ISO_URL" -o "$iso_temp" || {
        rm -f "$iso_temp"
        return 1
      }
    [ -s "$iso_temp" ] || {
      echo "ERROR: The downloaded ISO is empty."
      rm -f "$iso_temp"
      return 1
    }
    mv "$iso_temp" "$iso_path"
  fi

  # If only an ISO exists, create an empty virtual disk for Windows Setup.
  if [ ! -s "$image_path" ] && [ -s "$iso_path" ]; then
    d.stat "Creating a ${VM_DISK_SIZE_GB} GB Windows QCOW2 disk..."
    $DOCKER_RUN "qemu-img create -f qcow2 windows11.qcow2 ${VM_DISK_SIZE_GB}G" || return 1
  fi

  if [ ! -s "$image_path" ]; then
    RED='\033[38;2;212;89;89m'
    RESET='\033[0m'
    printf "${RED}ERROR: No Windows disk or installation ISO was found.${RESET}\n"
    echo "Upload one of these files in the Pterodactyl file manager:"
    echo "  home/container/windows11.qcow2"
    echo "  home/container/windows11.iso"
    echo "A .qcow2 file must be a real bootable disk image; do not create an empty file."
    return 1
  fi

  printf 'change vnc password\n%s\n' "$user_passwd" > "$vm_dir/qemu_cmd.txt"
}


ensure_windows11_vm_support() {
  d.stat "Checking UEFI and virtual TPM support..."

  $DOCKER_RUN "apk add --no-cache swtpm ovmf \
    --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community \
    --repository=https://dl-cdn.alpinelinux.org/alpine/edge/main" || {
      echo "ERROR: Could not install swtpm/ovmf."
      return 1
    }

  $DOCKER_RUN "test -s /usr/share/OVMF/OVMF_CODE.fd && \
    test -s /usr/share/OVMF/OVMF_VARS.fd" || {
      echo "ERROR: OVMF firmware files were not found."
      return 1
    }

  # Keep a writable and persistent copy of the UEFI variable store.
  $DOCKER_RUN "test -s OVMF_VARS.fd || \
    cp /usr/share/OVMF/OVMF_VARS.fd OVMF_VARS.fd" || return 1
}

write_vm_runner() {
  runner="$install_path/home/container/run-windows-vm.sh"

  cat >"$runner" <<'INNER_VM_SCRIPT'
#!/bin/bash
set -u

cleanup() {
  if [ -n "${SWTPM_PID:-}" ] && kill -0 "$SWTPM_PID" 2>/dev/null; then
    kill "$SWTPM_PID" 2>/dev/null || true
    wait "$SWTPM_PID" 2>/dev/null || true
  fi
  rm -f /home/container/swtpm-sock
}
trap cleanup EXIT INT TERM

cd /home/container || exit 1
mkdir -p tpmstate shared
rm -f swtpm-sock

echo "==> Starting virtual TPM 2.0 inside the QEMU session..."
swtpm socket \
  --tpm2 \
  --tpmstate dir=/home/container/tpmstate \
  --ctrl type=unixio,path=/home/container/swtpm-sock \
  --log file=/home/container/swtpm.log,level=20 \
  >/home/container/swtpm-console.log 2>&1 &
SWTPM_PID=$!

for _ in 1 2 3 4 5 6 7 8 9 10; do
  if ! kill -0 "$SWTPM_PID" 2>/dev/null; then
    echo "ERROR: swtpm exited before QEMU connected."
    cat /home/container/swtpm-console.log 2>/dev/null || true
    exit 1
  fi

  [ -S /home/container/swtpm-sock ] && break
  sleep 1
done

if [ ! -S /home/container/swtpm-sock ]; then
  echo "ERROR: swtpm socket was not created."
  cat /home/container/swtpm-console.log 2>/dev/null || true
  exit 1
fi

iso_args=()
if [ "${ATTACH_WINDOWS_ISO:-false}" = "true" ] && [ -s windows11.iso ]; then
  iso_args=(-cdrom windows11.iso -boot order=dc,menu=on)
fi

if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
  echo "ERROR: /dev/kvm is missing or not accessible inside the container."
  exit 1
fi

qemu-system-x86_64 \
  -machine q35,smm=on,accel=kvm \
  -m "${VM_MEMORY}" \
  -smp "${VM_CPUS}" \
  -cpu host \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE.fd \
  -drive if=pflash,format=raw,file=OVMF_VARS.fd \
  -chardev socket,id=chrtpm,path=/home/container/swtpm-sock \
  -tpmdev emulator,id=tpm0,chardev=chrtpm \
  -device tpm-tis,tpmdev=tpm0 \
  -nic user,hostfwd=tcp::"${RDP_PORT}"-:3389 \
  -drive file=windows11.qcow2,format=qcow2 \
  "${iso_args[@]}" \
  -drive file=fat:rw:shared,format=raw \
  -usbdevice tablet \
  -display vnc=127.0.0.1:1,password=on \
  -monitor stdio < qemu_cmd.txt
INNER_VM_SCRIPT

  chmod +x "$runner"
}

run_system() {
  prepare_vm_files || die
  ensure_windows11_vm_support || die
  write_vm_runner || die
  if [ -f $HOME/.do-not-start ]; then
    rm -rf $HOME/.do-not-start
    cp /etc/resolv.conf "$install_path/etc/resolv.conf" -v
    $DOCKER_RUN /bin/sh
    exit
  fi
  # Starting NoVNC
  d.stat "Starting noVNC server..."
  $install_path/alpine --kill-on-exit -r $install_path -b /dev -b /proc -b /sys -b /tmp -w "/home/container/noVNC1" /bin/sh -c "./utils/novnc_proxy --vnc localhost:5901 --listen 0.0.0.0:$SERVER_PORT" &>/dev/null &
  
  d.stat "Your server is now available at \033[1;32mhttp://$(curl --silent -L checkip.pterodactyl-installer.se):$SERVER_PORT"
  d.stat "your vnc password: $user_passwd nerver share it to anyone"
  # start qemu vm
  d.stat "starting windows 11..."
  d.stat "password: admin"
  attach_iso=false
  if [ -s "$install_path/home/container/windows11.iso" ] && [ "$DETACH_WINDOWS_ISO" != "true" ]; then
    d.stat "Windows installation ISO attached."
    attach_iso=true
  fi

  vm_cpus="$(nproc --all)"
  # The Alpine rootfs already contains its own /home/container directory.
  env - \
    HOME="$install_path/home/container" \
    VM_MEMORY="$VM_MEMORY" \
    VM_CPUS="$vm_cpus" \
    RDP_PORT="$RDP_PORT" \
    ATTACH_WINDOWS_ISO="$attach_iso" \
    "$install_path/alpine" \
      --kill-on-exit \
      -r "$install_path" \
      -b /dev -b /proc -b /sys -b /tmp \
      -w /home/container \
      /bin/bash /home/container/run-windows-vm.sh

  qemu_exit=$?
  if [ "$qemu_exit" -ne 0 ]; then
    echo "QEMU exited with code $qemu_exit"
    echo "TPM logs:"
    echo "  home/container/swtpm-console.log"
    echo "  home/container/swtpm.log"
  fi

  $DOCKER_RUN bash
}

cd "$install_path" || {
  mkdir -p "$install_path"
  cd "$install_path"
}

[ -d "bin" ] && run_system || bootstrap_system
