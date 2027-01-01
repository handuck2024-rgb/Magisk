##################################
# Magisk app internal scripts
##################################

run_delay() {
  (sleep $1; $2)&
}

env_check() {
  for file in busybox magiskboot magiskinit util_functions.sh boot_patch.sh; do
    [ -f "$MAGISKBIN/$file" ] || return 1
  done
  if [ "$2" -ge 25000 ]; then
    [ -f "$MAGISKBIN/magiskpolicy" ] || return 1
  fi
  if [ "$2" -ge 25210 ]; then
    # Skip preinit block device check in System mode (no boot partition,
    # no preinit block device exists by design). Detect System mode by
    # the presence of setup-magisk.sh installed by run_installer.
    if [ -f /system/etc/setup-magisk.sh ]; then
      : # System mode, skip preinit check
    elif [ -b "$MAGISKTMP/.magisk/block/preinit" ]; then
      : # Direct mode, preinit exists
    else
      return 2
    fi
  fi
  grep -xqF "MAGISK_VER='$1'" "$MAGISKBIN/util_functions.sh" || return 3
  grep -xqF "MAGISK_VER_CODE=$2" "$MAGISKBIN/util_functions.sh" || return 3
  return 0
}

cp_readlink() {
  if [ -z $2 ]; then
    cd $1
  else
    cp -af $1/. $2
    cd $2
  fi
  for file in *; do
    if [ -L $file ]; then
      local full=$(readlink -f $file)
      rm $file
      cp -af $full $file
    fi
  done
  chmod -R 755 .
  cd /
}

fix_env() {
  # Cleanup and make dirs
  rm -rf $MAGISKBIN/*
  mkdir -p $MAGISKBIN 2>/dev/null
  chmod 700 $NVBASE
  cp_readlink $1 $MAGISKBIN
  rm -rf $1
  chown -R 0:0 $MAGISKBIN
}

direct_install() {
  echo "- Flashing new boot image"
  flash_image $1/new-boot.img $2
  case $? in
    1)
      echo "! Insufficient partition size"
      return 1
      ;;
    2)
      echo "! $2 is read only"
      return 2
      ;;
  esac

  rm -f $1/new-boot.img
  fix_env $1
  run_migrations
  copy_preinit_files

  return 0
}

mount_system(){
  mount -o "$@",remount / 2>/dev/null
  mount -o "$@",remount /system 2>/dev/null
  mount -o remount,"$@" /dev/block/bootdevice/by-name/system /system 2>/dev/null
  return 0
}

check_mount(){
  mount_system rw

  tag=/system/etc/check-mount

  echo "check-mount" > "$tag"

  [ "$(cat "$tag")" != check-mount ] && exit 1

  rm -f "$tag"

  mount_system ro
}

check_install(){
  # Check install state
  case $(magisk -v) in
    27.0:SYSTEM:R ) ;;
    * )
      [ -z "$(magisk -v)" ] || exit 1
      ;;
  esac

  # Check mount system
  check_mount
}

run_installer(){
  # Default permissions
  umask 022

  if [ -d /sbin ]; then
    MAGISKTMP=/sbin
  else
    MAGISKTMP=/debug_ramdisk
  fi

  ui_print "- Extracting Magisk files"
  mount_system rw

  mkdir -p /system/etc/magisk/chromeos/ 2>/dev/null

  for file in $(ls ./magisk* ./*.sh) busybox stub.apk; do
    cp -f ./"$file" /system/etc/magisk/"$file"
  done

  cp -r ./chromeos/* /system/etc/magisk/chromeos/

  set_perm_recursive /system/etc/magisk/ 0 0 0750 0750

  cat << 'END' > /system/etc/setup-magisk.sh
#!/system/bin/sh
# Magisk On System
#默认权限
umask 022
#检测文件
[ -f /sbin/magisk -o -f /debug_ramdisk/magisk ] && exit 1
#检测目录
if [ ! -d /data/adb/magisk/ ]; then
  #创建目录
  mkdir -p /data/adb/magisk/
  #复制文件
  cp -r /system/etc/magisk/* /data/adb/magisk/
  #设置权限
  chmod 755 -R /data/adb/magisk/
fi
#创建目录
for dir in post-fs-data.d service.d; do
  #创建目录
  mkdir /data/adb/"$dir"/ 2>/dev/null
done
#创建文件
cat << 'EOF' > /data/adb/post-fs-data.d/mount-modules.sh
#!/system/bin/sh
# Magisk On System
#默认权限
umask 022
#挂载目录
su -t "1" -c "umount -l $(magisk --path)/.magisk/modules; mount -o bind,shared /data/adb/modules $(magisk --path)/.magisk/modules"
exit 0
EOF
#设置权限
chmod 755 /data/adb/post-fs-data.d/mount-modules.sh
#目标目录
MAGISKTMP=/sbin
#挂载分区
if mount | grep -q rootfs; then
  #挂载分区
  mount -o rw,remount /
  #删除目录
  rm -rf /root/
  #创建目录
  mkdir -m 750 /root/
  #链接文件
  ln /sbin/* /root
  #挂载分区
  mount -o ro,remount /
  mount -t tmpfs -o 'mode=0755' magisk /sbin
  #设置上下文
  chcon u:object_r:rootfs:s0 /sbin
  #链接文件
  ln -s /root/* /sbin
elif [ -e /sbin/ ]; then
  #挂载分区
  mount -t tmpfs -o 'mode=0755' magisk /sbin
  #设置上下文
  chcon u:object_r:rootfs:s0 /sbin
  #创建目录
  mkdir -p /dev/sysroot/
  #目标分区
  block="$(target="$(mount | grep ' / ' | xargs -n 1 | head -n 1)"; [ "$target" = /dev/root ] && echo "/dev/block/vda1" || echo "$target")"
  #挂载目录
  mount -o ro "$block" /dev/sysroot
  #挂载文件
  for file in /dev/sysroot/sbin/*; do
    #检测文件
    [ ! -e "$file" ] && break
    #挂载文件
    if [ -L "$file" ]; then
      #复制文件
      cp -af "$file" /sbin
    else
      #创建文件
      touch /sbin/"$(basename "$file")"
      #挂载文件
      mount -o bind "$file" /sbin/"$(basename "$file")"
    fi
  done
  #卸载目录
  umount -l /dev/sysroot/
  #删除目录
  rm -rf /dev/sysroot/
else
  #目标目录
  MAGISKTMP=/debug_ramdisk
  #挂载分区
  mount -t tmpfs -o 'mode=0755' magisk /debug_ramdisk
fi
#检测挂载
if ! grep -q ' /cache ' /proc/mounts; then
  #挂载分区
  mount -t tmpfs -o 'mode=0755' tmpfs /cache
fi
#创建目录
for dir in block mirror worker; do
  #创建目录
  mkdir -p "$MAGISKTMP"/.magisk/"$dir"/
done
#切换目录
cd /system/etc/magisk
#创建文件
touch "$MAGISKTMP"/.magisk/config
#复制核心文件
for file in magisk32 magisk64 magiskinit magiskpolicy; do
  #复制文件
  cp ./"$file" "$MAGISKTMP"/"$file" 2>/dev/null
  #设置权限
  chmod 755 "$MAGISKTMP"/"$file" 2>/dev/null
done
#设置权限
chmod 750 "$MAGISKTMP"/magiskinit
#切换目录
cd "$MAGISKTMP"
#链接文件
[ -f "$MAGISKTMP"/magisk64 ] && ln -s ./magisk64 ./magisk || ln -s ./magisk32 ./magisk
ln -s ./magisk ./resetprop
ln -s ./magiskpolicy ./supolicy
ln -s ./magisk ./su
#切换目录
cd /
#检测状态
if [ "$(getenforce)" != Disabled ]; then
  #查找文件
  for rule in $(find /data/adb/modules/ /data/adb/modules_update/ -name "sepolicy.rule" 2>/dev/null); do
    #修补文件
    patch="$patch --apply $rule"
  done
  #查找文件
  for file in /sys/fs/selinux/policy /sepolicy /sepolicy_debug /sepolicy.unlocked /system/etc/selinux/precompiled_sepolicy /vendor/etc/selinux/precompiled_sepolicy /odm/etc/selinux/precompiled_sepolicy; do
    #检测文件
    [ ! -f "$file" ] && continue
    #目标文件
    sepolicy="$file"
    #退出循环
    break
  done
  #修补文件
  "$MAGISKTMP"/magiskpolicy --load "$sepolicy" --live --magisk "$patch"
fi
exit 0
END

  set_perm /system/etc/setup-magisk.sh 0 0 0750

  context="$(id -Z)"

  [ -z "$context" ] && context=u:r:init:s0

  cat << END > /system/etc/init/magisk.rc
on post-fs-data
    #挂载分区
    exec $context 0 0 -- /system/bin/sh /system/etc/setup-magisk.sh
    #Magisk
    start logd
    exec u:r:magisk:s0 0 0 -- $MAGISKTMP/magisk --post-fs-data

on property:vold.decrypt=trigger_restart_framework
    exec u:r:magisk:s0 0 0 -- $MAGISKTMP/magisk --service

on nonencrypted
    exec u:r:magisk:s0 0 0 -- $MAGISKTMP/magisk --service

on property:sys.boot_completed=1
    exec u:r:magisk:s0 0 0 -- $MAGISKTMP/magisk --boot-complete

on property:init.svc.zygote=stopped
    exec u:r:magisk:s0 0 0 -- $MAGISKTMP/magisk --zygote-restart
END

  set_perm /system/etc/init/magisk.rc 0 0 0644

  mount_system ro

  ui_print "- Launch Magisk Daemon"
  cd /

  sh /system/etc/setup-magisk.sh

  "$MAGISKTMP"/magisk --post-fs-data
  "$MAGISKTMP"/magisk --service
  "$MAGISKTMP"/magisk --boot-complete
}

restore_system() {
  mount_system rw

  rm -rf \
  /system/etc/magisk /system/etc/init/magisk.rc /system/etc/setup-magisk.sh

  mount_system ro
  return 0
}

run_uninstaller() {
  rm -rf /dev/tmp
  mkdir -p /dev/tmp/install
  unzip -o "$1" "assets/*" "lib/*" -d /dev/tmp/install
  INSTALLER=/dev/tmp/install sh /dev/tmp/install/assets/uninstaller.sh dummy 1 "$1"
}

restore_imgs() {
  [ -z $SHA1 ] && return 1
  local BACKUPDIR=/data/magisk_backup_$SHA1
  [ -d $BACKUPDIR ] || return 1

  get_flags
  find_boot_image

  for name in dtb dtbo; do
    [ -f $BACKUPDIR/${name}.img.gz ] || continue
    local IMAGE=$(find_block $name$SLOT)
    [ -z $IMAGE ] && continue
    flash_image $BACKUPDIR/${name}.img.gz $IMAGE
  done
  [ -f $BACKUPDIR/boot.img.gz ] || return 1
  flash_image $BACKUPDIR/boot.img.gz $BOOTIMAGE
}

post_ota() {
  cd $NVBASE
  cp -f $1 bootctl
  rm -f $1
  chmod 755 bootctl
  ./bootctl hal-info || return
  SLOT_NUM=0
  [ $(./bootctl get-current-slot) -eq 0 ] && SLOT_NUM=1
  ./bootctl set-active-boot-slot $SLOT_NUM
  cat << EOF > post-fs-data.d/post_ota.sh
/data/adb/bootctl mark-boot-successful
rm -f /data/adb/bootctl
rm -f /data/adb/post-fs-data.d/post_ota.sh
EOF
  chmod 755 post-fs-data.d/post_ota.sh
  cd /
}

add_hosts_module() {
  # Do not touch existing hosts module
  [ -d $NVBASE/modules/hosts ] && return
  cd $NVBASE/modules
  mkdir -p hosts/system/etc
  cat << EOF > hosts/module.prop
id=hosts
name=Systemless Hosts
version=1.0
versionCode=1
author=Magisk
description=Magisk app built-in systemless hosts module
EOF
  magisk --clone /system/etc/hosts hosts/system/etc/hosts
  touch hosts/update
  cd /
}

adb_pm_install() {
  local tmp=/data/local/tmp/temp.apk
  cp -f "$1" $tmp
  chmod 644 $tmp
  su 2000 -c pm install -g $tmp || pm install -g $tmp || su 1000 -c pm install -g $tmp
  local res=$?
  rm -f $tmp
  if [ $res = 0 ]; then
    appops set "$2" REQUEST_INSTALL_PACKAGES allow
  fi
  return $res
}

check_boot_ramdisk() {
  # Create boolean ISAB
  ISAB=true
  [ -z $SLOT ] && ISAB=false

  # If we are A/B, then we must have ramdisk
  $ISAB && return 0

  # If we are using legacy SAR, but not A/B, assume we do not have ramdisk
  if $LEGACYSAR; then
    # Override recovery mode to true
    RECOVERYMODE=true
    return 1
  fi

  return 0
}

check_encryption() {
  if $ISENCRYPTED; then
    if [ $SDK_INT -lt 24 ]; then
      CRYPTOTYPE="block"
    else
      # First see what the system tells us
      CRYPTOTYPE=$(getprop ro.crypto.type)
      if [ -z $CRYPTOTYPE ]; then
        # If not mounting through device mapper, we are FBE
        if grep ' /data ' /proc/mounts | grep -qv 'dm-'; then
          CRYPTOTYPE="file"
        else
          # We are either FDE or metadata encryption (which is also FBE)
          CRYPTOTYPE="block"
          grep -q ' /metadata ' /proc/mounts && CRYPTOTYPE="file"
        fi
      fi
    fi
  else
    CRYPTOTYPE="N/A"
  fi
}

##########################
# Non-root util_functions
##########################

mount_partitions() {
  [ "$(getprop ro.build.ab_update)" = "true" ] && SLOT=$(getprop ro.boot.slot_suffix)
  # Check whether non rootfs root dir exists
  SYSTEM_AS_ROOT=false
  grep ' / ' /proc/mounts | grep -qv 'rootfs' && SYSTEM_AS_ROOT=true

  LEGACYSAR=false
  grep ' / ' /proc/mounts | grep -q '/dev/root' && LEGACYSAR=true
}

get_flags() {
  KEEPVERITY=$SYSTEM_AS_ROOT
  ISENCRYPTED=false
  [ "$(getprop ro.crypto.state)" = "encrypted" ] && ISENCRYPTED=true
  KEEPFORCEENCRYPT=$ISENCRYPTED
  if [ -n "$(getprop ro.boot.vbmeta.device)" -o -n "$(getprop ro.boot.vbmeta.size)" ]; then
    PATCHVBMETAFLAG=false
  elif getprop ro.product.ab_ota_partitions | grep -wq vbmeta; then
    PATCHVBMETAFLAG=false
  else
    PATCHVBMETAFLAG=true
  fi
  [ -z $RECOVERYMODE ] && RECOVERYMODE=false
}

run_migrations() { return; }

grep_prop() { return; }

#############
# Initialize
#############

app_init() {
  mount_partitions
  RAMDISKEXIST=false
  check_boot_ramdisk && RAMDISKEXIST=true
  get_flags
  run_migrations
  SHA1=$(grep_prop SHA1 $MAGISKTMP/.magisk/config)
  check_encryption
}

export BOOTMODE=true
