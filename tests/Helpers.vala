// Shared by the tests: a private session bus, waiting, and walking widget trees

private TestDBus? test_bus = null;

// A bus of the test's own, so nothing reaches the person's session. False means the test cannot run here.
bool start_display_and_bus () {
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return false;
    }
    var display = Environment.get_variable ("DISPLAY");
    var runtime = Environment.get_variable ("XDG_RUNTIME_DIR");
    test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    // GTestDBus clears these along with the bus address
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    if (runtime != null) {
        Environment.set_variable ("XDG_RUNTIME_DIR", runtime, true);
    }
    return Gtk.init_check ();
}

delegate bool Condition ();

void wait_for (Condition condition) {
    var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
    while (!condition ()) {
        assert_true (get_monotonic_time () < deadline);
        MainContext.default ().iteration (false);
    }
}

void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> into) {
    if (root.get_type ().is_a (type)) {
        into.add (root);
    }
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

bool has_text (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    for (int i = 0; i < labels.length; i++) {
        if (((Gtk.Label) labels[i]).label == text) {
            return true;
        }
    }
    return false;
}

Gtk.Button button_labelled (Gtk.Widget root, string label) {
    var buttons = all (root, typeof (Gtk.Button));
    for (int i = 0; i < buttons.length; i++) {
        var button = (Gtk.Button) buttons[i];
        if (button.label == label) {
            return button;
        }
    }
    assert_not_reached ();
}
