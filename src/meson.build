config_vala = configure_file(input: 'Config.vala.in', output: '@BASENAME@', configuration: conf_data)

# Everything but main(), which the tests compile too
portal_sources = files(
    'Access/Choice.vala',
    'Access/Dialog.vala',
    'Access/LocationDialog.vala',
    'Access/Portal.vala',
    'Account' / 'Dialog.vala',
    'Account' / 'Portal.vala',
    'AppChooser/AppButton.vala',
    'AppChooser/Dialog.vala',
    'AppChooser/Portal.vala',
    'Background/NotificationRequest.vala',
    'Background/PendingRequest.vala',
    'Background/Portal.vala',
    'ScreenCast/MonitorTracker/Interface.vala',
    'ScreenCast/MonitorTracker/Monitor.vala',
    'ScreenCast/MonitorTracker/MonitorTracker.vala',
    'ScreenCast/Dialog.vala',
    'ScreenCast/Portal.vala',
    'ScreenCast/SelectionRow.vala',
    'ScreenCast/Session.vala',
    'ScreenCast/SourceList.vala',
    'RemoteDesktop/Clipboard.vala',
    'RemoteDesktop/Dialog.vala',
    'RemoteDesktop/Portal.vala',
    'RemoteDesktop/Session.vala',
    'GlobalShortcuts/Portal.vala',
    'InputCapture/Portal.vala',
    'Print/Portal.vala',
    'Print/Request.vala',
    'Screenshot/Portal.vala',
    'Screenshot/SetupDialog.vala',
    'Screenshot/Utils.vala',
    'Wallpaper/Portal.vala',
    'DesktopIntegration.vala',
    'ExternalWindow.vala',
    'Grant.vala',
    'LayerShellPrompt.vala',
    'LockMonitor.vala',
    'PortalDialog.vala',
    'PortalRequest.vala',
)

portal_deps = [
        act_dep,
        adw_dep,
        glib_dep,
        gobject_dep,
        gio_dep,
        gio_unix_dep,
        granite_dep,
        gtk_deps,
        gtk_unix_print_dep,
        pantheon_wayland_dep,
        x11_dep
]

executable(
    meson.project_name(),
    portal_sources,
    config_vala,
    'XdgDesktopPortalPantheon.vala',
    icon_res,
    dependencies: portal_deps,
    install: true,
    install_dir: libexecdir
)

# Built only for `meson test`. Declared here because Meson can only keep the program's same-named files apart
# from the directory above them. The test files are copied in, as valac wants them below the build directory.
test_sources = []
foreach name : ['PortalsTest.vala', 'Fakes.vala', 'Helpers.vala']
    test_sources += configure_file(input: '..' / 'tests' / name, output: name, copy: true)
endforeach

# The program's own settings, which are not installed yet
configure_file(input: '..' / 'data' / 'gschema.xml', output: 'portals.gschema.xml', copy: true)
test_schemas = custom_target('test-schemas',
    input: '..' / 'data' / 'gschema.xml',
    output: 'gschemas.compiled',
    command: [find_program('glib-compile-schemas'), '--targetdir', '@OUTDIR@', '@OUTDIR@'],
    build_by_default: false,
)

test('portals', executable(
    'test-portals',
    test_sources,
    portal_sources,
    config_vala,
    icon_res,
    dependencies: [portal_deps, meson.get_compiler('vala').find_library('posix')],
    build_by_default: false,
), env: {'GSETTINGS_BACKEND': 'memory', 'GSETTINGS_SCHEMA_DIR': meson.current_build_dir()},
    depends: test_schemas, timeout: 90)
