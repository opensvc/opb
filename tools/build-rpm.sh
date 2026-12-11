#!/usr/bin/env bash

set -a

RPMBUILDTOP="$ROOTSCRIPTS/tmp/rpmbuild/${OSVCDIST}"
SPECFILE="$RPMBUILDTOP/SPECS/opensvc.spec"
CHANGELOG=$(changelog)

PATTERN=$(gen_pattern)
echo 
echo "PATTERN <$PATTERN>"
echo 

function set_rpmmacros()
{
	cat - <<-EOF >/root/.rpmmacros
%_signature gpg
%_gpg_path /root/.gnupg
%_gpg_name OpenSVC
%_gpgbin /usr/bin/gpg
EOF
}

function prepare_rpmbuildtop {
    SOURCES="$RPMBUILDTOP/SOURCES"
    for DIR in BUILD RPMS SOURCES SPECS SRPMS
    do
        mkdir -p $RPMBUILDTOP/$DIR
    done
    ( cd ${OSVC} && \
      git config tar.umask 0022 && \
      git archive --prefix=opensvc-${PATTERN}/ --format=tar.gz HEAD > \
      $SOURCES/opensvc-${PATTERN}.tar.gz )
}

function gen_spec {
local LRELEASE="$PATTERN"
local LSOURCE0="opensvc-${PATTERN}"

cat - <<-EOF >$SPECFILE
Summary: $SUMMARYSRV
Name: opensvc
URL: https://www.opensvc.com
Vendor: OpenSVC
Version: $LRELEASE
Release: 1%{?dist}
Source0: ${LSOURCE0}.tar.gz
%{?el7:Requires: systemd}
%{?el8:Requires: systemd-rpm-macros}
%{?el9:Requires: systemd-rpm-macros}
%{?el10:Requires: systemd-rpm-macros}
License: ASL 2.0
# sha256 file digests: md5 ones can not be verified on fips enabled systems.
# every supported rpm (rhel7 and later) handles sha256.
%define _source_filedigest_algorithm 8
%define _binary_filedigest_algorithm 8
%define _source_payload w9.gzdio
%define _binary_payload w9.gzdio
%define osvc_server_binary_name om
%define osvc_client_binary_name ox
%define debug_package %{nil}
%define _enable_debug_packages 0
%global completions_dir %( pkg-config --variable=completionsdir bash-completion )

%description
$(echo ${DESCRIPTIONSRV}|fold -s)

%package server
Summary: $SUMMARYSRV
Provides: /usr/bin/%{osvc_server_binary_name}
# Obsoletes alone replaces the opensvc v2 package. No "Provides: opensvc":
# dnf, yum and zypper remove match provides, so "dnf remove opensvc" would
# remove opensvc-server, and no package requires opensvc
Obsoletes: opensvc < 2.2
Requires: nftables
%{?el8:Recommends: sg3-utils, bash-completion, opensvc-client, opensvc-webapp}
%{?el9:Recommends: sg3-utils, bash-completion, opensvc-client, opensvc-webapp}
%{?el10:Recommends: sg3-utils, bash-completion, opensvc-client, opensvc-webapp}
%{?suse_version:Recommends: opensvc-webapp}
%description server
$DESCRIPTIONSRV

%package client
Summary: $SUMMARYCLI
Provides: /usr/bin/%{osvc_client_binary_name}
%description client
$DESCRIPTIONCLI

%prep
echo "OSVC: ROOTSCRIPTS = $ROOTSCRIPTS"
echo "OSVC: RPMBUILDTOP = $RPMBUILDTOP"
echo "OSVC: BUILDROOT = %{buildroot}"

%setup -q -n %{name}-${PATTERN}
echo ${TAG} > util/version/text/VERSION

%build
make om
make ox
strip --strip-all bin/*

%check
./bin/%{osvc_server_binary_name} node --version > binary.commit
grep -qw ${TAG} binary.commit && echo "PASS: om binary version OK" || (echo "FAIL: om binary version did not match current commit ($TAG)" && exit 1)

%install
#rm -rf "%{buildroot}"
install -m 0755 -d "%{buildroot}"
install -Dpm 0644 $ROOTSCRIPTS/files/systemd.opensvc-server.service %{buildroot}%{_unitdir}/opensvc-server.service
install -Dpm 0644 $ROOTSCRIPTS/files/systemd.opensvc-slice.conf %{buildroot}%{_unitdir}/opensvc.slice.d/10-opensvc-server.conf
install -Dpm 0644 $ROOTSCRIPTS/files/systemd.opensvc-slice.conf %{buildroot}%{_unitdir}/opensvc-.slice.d/10-opensvc-server.conf

# /usr/bin/om
install -Dpm 0755 bin/%{osvc_server_binary_name} %{buildroot}%{_bindir}/%{osvc_server_binary_name}
install -Dpm 0755 bin/%{osvc_server_binary_name} $ROOTSCRIPTS/out/${OSVCDIST}/%{osvc_server_binary_name}.${OSVCDIST}

# /usr/bin/ox
install -Dpm 0755 bin/%{osvc_client_binary_name} %{buildroot}%{_bindir}/%{osvc_client_binary_name}
install -Dpm 0755 bin/%{osvc_client_binary_name} $ROOTSCRIPTS/out/${OSVCDIST}/%{osvc_client_binary_name}.${OSVCDIST}

# /etc/opensvc
mkdir -p %{buildroot}%{_sysconfdir}/opensvc

# /var/lib/opensvc
mkdir -p %{buildroot}%{_localstatedir}/lib/opensvc

# /var/log/opensvc
mkdir -p %{buildroot}%{_localstatedir}/log/opensvc

# /usr/share/opensvc/compliance
# om node compliance update installs there the modules of the collector
mkdir -p %{buildroot}%{_datadir}/opensvc/compliance

# /usr/share/bash-completion/completions/o[m|x]
mkdir -p %{buildroot}%{completions_dir}
%{buildroot}%{_bindir}/%{osvc_server_binary_name} completion bash > %{buildroot}%{completions_dir}/%{osvc_server_binary_name}
%{buildroot}%{_bindir}/%{osvc_client_binary_name} completion bash > %{buildroot}%{completions_dir}/%{osvc_client_binary_name}

# /usr/share/doc/opensvc
mkdir -p %{buildroot}%{_datadir}/doc/opensvc

%pre

%pre server
# witness flags left by an aborted transaction must not act on a later one
# (opensvc_v2_was_running: the former name of opensvc_v2_was_active)
rm -f /run/opensvc_v2_was_active /run/opensvc_v2_was_enabled /run/opensvc_v2_was_running
# check if v2 is running: a running v2 agent is the migration of a cluster node
if [ \$1 -eq 1 ]; then
    if systemctl is-active opensvc-agent.service >/dev/null 2>&1; then
        echo "opensvc-server: migration from a running opensvc v2 agent"
        touch /run/opensvc_v2_was_active
        # like the deb preinst: no orchestration before the config migration
        # and om cluster thaw
        if [ -d /var/lib/opensvc/node ]; then
            echo "opensvc-server: node frozen until 'om cluster thaw'"
            touch /var/lib/opensvc/node/frozen
        fi
        # keep the boot setting of the v2 agent for the v3 daemon
        # the string: the exit code is 0 for static, alias, enabled-runtime too
        if [ "\$(systemctl is-enabled opensvc-agent.service 2>/dev/null)" = enabled ]; then
            touch /run/opensvc_v2_was_enabled
        fi
    elif rpm -q opensvc >/dev/null 2>&1; then
        echo "opensvc-server: opensvc v2 agent not running: no migration, node not frozen, opensvc-server not enabled, not started"
    fi
fi

%post server
%systemd_post opensvc-server.service

%preun server
%systemd_preun opensvc-server.service

%postun server
%systemd_postun_with_restart opensvc-server.service

if [ \$1 -eq 0 ]; then
    # complete package uninstall
    if [ -L /usr/share/opensvc/bin/om ]; then
        echo "opensvc-server: removing compatibility symlink /usr/share/opensvc/bin/om"
        rm -f /usr/share/opensvc/bin/om || :
    fi
    rmdir /usr/share/opensvc/bin >/dev/null 2>&1 || :
    rmdir /usr/share/opensvc >/dev/null 2>&1 || :
fi

%posttrans server
if [ -f /run/opensvc_v2_was_active ]; then
    systemctl daemon-reload >/dev/null 2>&1 || :
    if [ -f /run/opensvc_v2_was_enabled ]; then
        if systemctl enable --now opensvc-server.service >/dev/null 2>&1; then
            echo "opensvc-server: enabled and started"
        else
            echo "opensvc-server: warning: enable and start failed, see 'systemctl status opensvc-server'"
        fi
    elif systemctl start opensvc-server.service >/dev/null 2>&1; then
        echo "opensvc-server: started, not enabled at boot (opensvc-agent was not enabled)"
    else
        echo "opensvc-server: warning: start failed, see 'systemctl status opensvc-server'"
    fi
    rm -f /run/opensvc_v2_was_enabled || :

    if [ -d /usr/share/opensvc/opensvc ]; then
        echo "opensvc-server: cleaning up legacy /usr/share/opensvc/opensvc"
        rm -rf /usr/share/opensvc/opensvc /usr/share/opensvc/bin/init || :
    fi

    # create symlink /usr/share/opensvc/bin/om -> /usr/bin/om
    # avoids error "-bash: /usr/share/opensvc/bin/om: No such file or directory" just after upgrade
    mkdir -p /usr/share/opensvc/bin
    ln -sf %{_bindir}/om /usr/share/opensvc/bin/om

    rm -f /run/opensvc_v2_was_active || :
fi

# remove legacy om bash function
if [ -f /etc/profile.d/opensvc.sh ]; then
    grep -q '/usr/share/opensvc/bin/om' /etc/profile.d/opensvc.sh && {
        echo "opensvc-server: deleting legacy v2 /etc/profile.d/opensvc.sh"
        rm -f /etc/profile.d/opensvc.sh || :
    } || :
fi


%files server
%defattr(0644,root,root,0755)
%config(noreplace) %{_sysconfdir}/opensvc
%{_localstatedir}/lib/opensvc
%{_localstatedir}/log/opensvc
%{completions_dir}/%{osvc_server_binary_name}
%{_datadir}/doc/opensvc
%dir %{_datadir}/opensvc
%{_datadir}/opensvc/compliance
%attr(0755, root, root) %{_bindir}/%{osvc_server_binary_name}
%{_unitdir}/opensvc-server.service
%dir %{_unitdir}/opensvc.slice.d
%{_unitdir}/opensvc.slice.d/10-opensvc-server.conf
%dir %{_unitdir}/opensvc-.slice.d
%{_unitdir}/opensvc-.slice.d/10-opensvc-server.conf

%files client
%defattr(0644,root,root,0755)
%attr(0755, root, root) %{_bindir}/%{osvc_client_binary_name}
%{completions_dir}/%{osvc_client_binary_name}

%changelog
$CHANGELOG

EOF
}

# The spec installs the bash completions in the directory given by the
# bash-completion pkg-config file. Without it (bash-completion-devel on
# SUSE), the directory is empty and the completions land in /om and /ox.
function check_completions_dir {
    local dir=$(pkg-config --variable=completionsdir bash-completion 2>/dev/null)
    [[ -n $dir ]] || {
        echo "bash-completion completionsdir is empty: install pkg-config and the bash-completion pkg-config file in the ${OSVCDIST} image"
        return 1
    }
    echo "bash completions dir: $dir"
}

# Highest glibc symbol version the packages may require, per distro whose
# glibc changes during its life (SLES service packs). The build image must
# be the oldest supported SP: a newer one makes the packages require a
# newer glibc, and they no longer install on the older SPs.
declare -A GLIBC_MAX=( [sles15]=2.31 )

function check_glibc_max {
    local max=${GLIBC_MAX[$OSVCDIST]:-}
    local rpm req
    for rpm in $RPMBUILDTOP/RPMS/$ARCH/*.rpm
    do
        req=$(rpm -qp --requires $rpm | grep -oE 'GLIBC_[0-9]+\.[0-9]+(\.[0-9]+)?' | sed 's/GLIBC_//' | sort -uV | tail -1)
        echo "$(basename $rpm) requires glibc ${req:-(none)}, max ${max:-(not set)}"
        [[ -z $max || -z $req ]] && continue
        [[ $(printf '%s\n%s\n' "$req" "$max" | sort -V | tail -1) == "$max" ]] || {
            echo "$(basename $rpm) requires glibc $req, newer than $max: check the ${OSVCDIST} image base"
            return 1
        }
    done
}

function build_rpm {
    #rpmbuild --debug --define "osvc_chrootpkg $CHROOTPKG" --define "_topdir $ROOTSCRIPTS/tmp/rpmbuild/${OSVCDIST}" --clean -ba $SPECFILE
    run_rpmbuild $ROOTSCRIPTS/tmp/rpmbuild-${OSVCDIST}.log --define "_topdir $ROOTSCRIPTS/tmp/rpmbuild/${OSVCDIST}" --clean -ba $SPECFILE
    ret=$?
echo
    echo "rpmbuild ret code <$ret>"
echo
    #source only#rpmbuild --debug --undefine _rpmfilename --define "_topdir $ROOTSCRIPTS/tmp/rpmbuild/${OSVCDIST}" --clean -ba $SPECFILE
    #BUILDROOT=${BUILDROOT}
    #echo BUILDROOT=$BUILDROOT
    echo RPMBUILDTOP=$RPMBUILDTOP
    which rpmlint >/dev/null 2>&1 && {
        find $RPMBUILDTOP -name \*.rpm | xargs -I @ -n1 sh -c 'echo -e "\n=> rpmlinting @"; sha256sum @; rpmlint @ ; echo'
    }
    [[ $ret -eq 0 ]] || return $ret
    check_glibc_max
}

function check_gpg_sign()
{
    pkgfile=$1
    refkey=$2

    pkgkey=$(rpm -qp --qf '%|DSAHEADER?{%{DSAHEADER:pgpsig}}:{%|RSAHEADER?{%{RSAHEADER:pgpsig}}:{(none)}|}|\n' ${pkgfile} | awk '{print $NF}')
    [[ ${refkey} != ${pkgkey} ]] && {
	    echo "package $pkgfile is not signed with expected gpg key ${refkey}"
	    exit 1
    }
}

function expose_data {
    DATAROOT="$ROOTSCRIPTS/out/$OSVCDIST"

    test -d $DATAROOT && rm -rf $DATAROOT
    mkdir -p $DATAROOT

    # source rpm file
    ARTIFACT="$DATAROOT/opensvc.$CURRENT_COMMIT.$OSVCDIST"
    echo "REPO=$OSVCREPO" | sed -e 's/-rpms/-srpms/' >> $ARTIFACT
    SRPMF=$(ls -1 $RPMBUILDTOP/SRPMS/*.rpm)
    SRPM=$(basename $SRPMF)
    cp -f $RPMBUILDTOP/SRPMS/$SRPM $DATAROOT
    echo "SRPM=$SRPM" >> $ARTIFACT
    echo "PKGARCH=source" >> $ARTIFACT
   
    SRPMSHA256=$(sha256sum $DATAROOT/$SRPM | awk '{print $1}')
    echo "SRPMSHA256=$SRPMSHA256" >> $ARTIFACT

    echo "PATTERN=$PATTERN" >> $ARTIFACT

    echo
    cat $ARTIFACT
    echo
    check_data $ARTIFACT REPO SRPM SRPMSHA256 PATTERN || return 1

    # binary rpm files
    for prefix in opensvc-client opensvc-server
    do
        ARTIFACT="$DATAROOT/$prefix.$CURRENT_COMMIT.$OSVCDIST"

        echo "REPO=$OSVCREPO" >> $ARTIFACT
    
        RPMF=$(ls -1 $RPMBUILDTOP/RPMS/$ARCH/$prefix*.rpm)
	RPM=$(basename $RPMF)
        cp -f $RPMBUILDTOP/RPMS/$ARCH/$RPM $DATAROOT
        echo "RPM=$RPM" >> $ARTIFACT
        echo "PKGARCH=$ARCH" >> $ARTIFACT
    
        RPMSHA256=$(sha256sum $DATAROOT/$RPM | awk '{print $1}')
        echo "RPMSHA256=$RPMSHA256" >> $ARTIFACT

        echo "PATTERN=$PATTERN" >> $ARTIFACT
    
        echo
        ls -l $DATAROOT
        echo
        cat $ARTIFACT
        echo
        check_data $ARTIFACT REPO RPM RPMSHA256 || return 1
    done

    # sign pkg
    rpmsign --addsign $DATAROOT/*.rpm || return 1
    for pkg in $(ls -1 $DATAROOT/*.rpm)
    do
        check_gpg_sign $pkg $GPGKEYID
    done

    return 0
}

function cleanup {
    rm -rf $RPMBUILDTOP
}

echo "==> Cleanup"
cleanup || exit 1

echo "==> Setup gpg"
setup_gpg_repo

echo "==> Setup rpmmacros"
set_rpmmacros

echo "==> Preparing buildroot"
prepare_rpmbuildtop || exit 1

echo "==> Checking bash completions dir"
check_completions_dir || exit 1

echo "==> Preparing rpm specfile"
gen_spec || exit 1

echo "==> Building rpm package"
build_rpm || exit 1

echo "==> Exposing generated datas"
expose_data || exit 1

echo "==> Cleanup"
cleanup || exit 1
