
Name:           oculus-portals
Version:        27.0
Release:        %autorelease -b 19
Summary:        Desktop portal backends of Oculus Desktop
License:        LGPL-2.1-or-later AND GPL-3.0-or-later
URL:            https://github.com/oculus-desktop/oculus-portals
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  xorg-x11-server-Xvfb
BuildRequires:  dbus-daemon
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(accountsservice)
BuildRequires:  pkgconfig(gio-2.0)
BuildRequires:  pkgconfig(gio-unix-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-7)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(gtk4-wayland)
BuildRequires:  pkgconfig(gtk4-x11)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(gtk4-unix-print)
BuildRequires:  pkgconfig(pantheon-wayland-1)
BuildRequires:  pkgconfig(systemd)
BuildRequires:  pkgconfig(x11)
BuildRequires:  systemd-rpm-macros

%description
The xdg-desktop-portal backends that show the desktop's dialogs to sandboxed
apps.

It originated at elementary OS (https://github.com/elementary/portals) and is
now maintained by Oculus Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%install
%meson_install
%find_lang xdg-desktop-portal-pantheon

%check
# as the repositories' CI runs them: a virtual X display, no accessibility bus, software rendering
export LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GDK_BACKEND=x11
export XDG_RUNTIME_DIR="$(mktemp -d)"
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- meson test -C %{_vpath_builddir} --print-errorlogs --timeout-multiplier 3

%post
%systemd_user_post xdg-desktop-portal-pantheon.service

%preun
%systemd_user_preun xdg-desktop-portal-pantheon.service

%postun
%systemd_user_postun xdg-desktop-portal-pantheon.service

%files -f xdg-desktop-portal-pantheon.lang
%license COPYING
%{_userunitdir}/xdg-desktop-portal-pantheon.service
%{_libexecdir}/xdg-desktop-portal-pantheon
%{_datadir}/dbus-1/services/org.freedesktop.impl.portal.desktop.pantheon.service
%{_datadir}/glib-2.0/schemas/xdg-desktop-portal-pantheon.gschema.xml
%{_metainfodir}/com.oculusdesktop.portals.metainfo.xml
%{_datadir}/xdg-desktop-portal/pantheon-portals.conf
%{_datadir}/xdg-desktop-portal/portals/pantheon.portal

%changelog
%autochangelog
