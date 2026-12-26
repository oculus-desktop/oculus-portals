// Stand-ins for the compositor, the notification server and the permission store. They answer from a thread of
// their own, because some portals call them with blocking calls.

[DBus (name = "org.freedesktop.impl.portal.PermissionStore")]
public class FakeStore : Object {
    [DBus (visible = false)]
    public HashTable<string, Variant> saved = new HashTable<string, Variant> (str_hash, str_equal);

    public void lookup (
        string table, string id,
        [DBus (signature = "a{sas}")] out Variant permissions, out Variant data
    ) throws Error {
        var entry = saved[table + "/" + id];
        if (entry == null) {
            throw new IOError.NOT_FOUND ("No entry");
        }
        permissions = new Variant.array (new VariantType ("{sas}"), {});
        data = entry;
    }

    public void set (
        string table, bool create, string id,
        [DBus (signature = "a{sas}")] Variant app_permissions, Variant data
    ) throws Error {
        saved[table + "/" + id] = data;
    }
}

[DBus (name = "org.freedesktop.Notifications")]
public class FakeNotifications : Object {
    public signal void action_invoked (uint32 id, string action_key);
    public signal void notification_closed (uint32 id, uint32 reason);

    [DBus (visible = false)]
    public uint32 last = 0;
    [DBus (visible = false)]
    public string body = "";

    public uint32 notify (
        string app_name, uint32 replaces_id, string app_icon, string summary, string body, string[] actions,
        HashTable<string, Variant> hints, int32 expire_timeout
    ) throws Error {
        this.body = body;
        return ++last;
    }

    public void close_notification (uint32 id) throws Error {
        notification_closed (id, 3);
    }
}

public struct FakeAccelerator {
    public string name;
    public uint mode_flags;
    public uint grab_flags;
}

[DBus (name = "org.gnome.Shell")]
public class FakeShell : Object {
    public signal void accelerator_activated (uint action, HashTable<string, Variant> details);
    public signal void accelerator_deactivated (uint action, HashTable<string, Variant> details);

    [DBus (visible = false)]
    public GenericArray<string> grabbed = new GenericArray<string> ();
    [DBus (visible = false)]
    public uint ungrabbed = 0;

    public uint[] grab_accelerators (FakeAccelerator[] accelerators) throws Error {
        grabbed.add (accelerators[0].name);
        // Ctrl+Q belongs to someone else
        return { accelerators[0].name == "<Control>q" ? 0 : (uint) grabbed.length };
    }

    public bool ungrab_accelerators (uint[] actions) throws Error {
        ungrabbed += actions.length;
        return true;
    }
}

[DBus (name = "org.gnome.Shell.Screenshot")]
public class FakeScreenshot : Object {
    [DBus (visible = false)]
    public bool works = true;
    [DBus (visible = false)]
    public string color = "good";

    public void screenshot (
        bool include_cursor, bool flash, string filename, out bool success, out string filename_used
    ) throws Error {
        success = works;
        filename_used = "/tmp/shot.png";
    }

    public void pick_color (out HashTable<string, Variant> result) throws Error {
        if (color == "none") {
            throw new IOError.CANCELLED ("Cancelled");
        }
        result = new HashTable<string, Variant> (str_hash, str_equal);
        if (color == "good") {
            result["color"] = new Variant ("(ddd)", 1.0, 0.5, 0.0);
        }
    }
}

public struct FakeApp {
    public string app_id;
    public HashTable<string, Variant> details;
}

[DBus (name = "com.oculusdesktop.gala.DesktopIntegration")]
public class FakeIntegration : Object {
    public FakeApp[] get_running_applications () throws Error {
        return {
            FakeApp () {
                app_id = "org.example.Editor.desktop", details = new HashTable<string, Variant> (str_hash, str_equal)
            }
        };
    }
}

[DBus (name = "org.freedesktop.Accounts.User")]
public class FakeUser : Object {
    [DBus (visible = false)]
    public string picture = "";

    public uint64 uid { get { return Posix.getuid (); } }
    public string user_name { owned get { return Environment.get_user_name (); } }
    public string real_name { owned get { return "Ada Example"; } }
    public string icon_file { owned get { return picture; } }
    public int account_type { get { return 0; } }
}

[DBus (name = "org.freedesktop.Accounts")]
public class FakeAccounts : Object {
    public ObjectPath find_user_by_name (string name) throws Error {
        return new ObjectPath ("/org/freedesktop/Accounts/User%u".printf ((uint) Posix.getuid ()));
    }

    public ObjectPath[] list_cached_users () throws Error {
        return { new ObjectPath ("/org/freedesktop/Accounts/User%u".printf ((uint) Posix.getuid ())) };
    }
}

public class Fakes : Object {
    public FakeUser user;
    public FakeStore store;
    public FakeNotifications notifications;
    public FakeShell shell;
    public FakeScreenshot screenshot;
    private MainContext context;

    public delegate void Task ();

    public Fakes (string address) {
        var ready = new AsyncQueue<string> ();
        new Thread<void*> ("fake-services", () => {
            context = new MainContext ();
            context.push_thread_default ();
            try {
                var bus = new DBusConnection.for_address_sync (
                    address,
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                );
                store = new FakeStore ();
                notifications = new FakeNotifications ();
                shell = new FakeShell ();
                screenshot = new FakeScreenshot ();
                user = new FakeUser ();
                bus.register_object ("/org/freedesktop/Accounts", new FakeAccounts ());
                bus.register_object ("/org/freedesktop/Accounts/User%u".printf ((uint) Posix.getuid ()), user);
                bus.register_object ("/org/freedesktop/impl/portal/PermissionStore", store);
                bus.register_object ("/org/freedesktop/Notifications", notifications);
                bus.register_object ("/org/gnome/Shell", shell);
                bus.register_object ("/org/gnome/Shell/Screenshot", screenshot);
                bus.register_object ("/com/oculusdesktop/gala/DesktopIntegration", new FakeIntegration ());
                foreach (unowned var name in new string[] {
                    "org.freedesktop.impl.portal.PermissionStore", "org.freedesktop.Notifications",
                    "org.freedesktop.Accounts",
                    "org.gnome.Shell", "org.gnome.Shell.Screenshot", "com.oculusdesktop.gala.DesktopIntegration"
                }) {
                    bus.call_sync (
                        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                        new Variant ("(su)", name, (uint32) 4), null, DBusCallFlags.NONE, -1
                    );
                }
            } catch (Error e) {
                error ("%s", e.message);
            }
            ready.push ("ready");
            new MainLoop (context).run ();
            return null;
        });
        ready.pop ();
    }

    // Puts everything they were told back as it was at first
    public void reset () {
        run (() => {
            store.saved.remove_all ();
            notifications.body = "";
            shell.grabbed = new GenericArray<string> ();
            shell.ungrabbed = 0;
            screenshot.works = true;
            screenshot.color = "good";
        });
    }

    // Runs on the stand-ins' thread and waits for it
    public void run (owned Task task) {
        var done = new AsyncQueue<string> ();
        var source = new IdleSource ();
        source.set_callback (() => {
            task ();
            done.push ("done");
            return Source.REMOVE;
        });
        source.attach (context);
        done.pop ();
    }
}
