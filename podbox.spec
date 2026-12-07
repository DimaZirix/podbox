Name:    podbox
Version: 1
Release: 2
Summary: podbox

Source0: podbox.sh
Source1: podbox_gui.cil

License: MIT

Requires(post): info
Requires(preun): info

Requires: podman
Requires: python3

BuildArch: noarch

%description
Podman sandbox for GUI applications

%install
mkdir -p %{buildroot}/%{_bindir}
install -p -m 755 %{SOURCE0} %{buildroot}/%{_bindir}
mkdir -p %{buildroot}/%{_datadir}/podbox
install -p -m 644 %{SOURCE1} %{buildroot}/%{_datadir}/podbox

%post
if [ -f "/usr/bin/podbox" ]; then
 unlink /usr/bin/podbox
fi
cp -s /usr/bin/podbox.sh /usr/bin/podbox

%preun
if [ -f "/usr/bin/podbox" ]; then
  unlink /usr/bin/podbox
fi

%files
%{_bindir}/podbox.sh
%{_datadir}/podbox/

%changelog
