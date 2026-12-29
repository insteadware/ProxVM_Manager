// The GTK stack's C interfaces, plus small helpers for the parts Swift cannot
// call directly: variadic functions, macros, and type checks.
#pragma once
#include <adwaita.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <glib-unix.h>
#include <libsoup/soup.h>
#include <sys/prctl.h>
#include <unistd.h>

static inline GType pvm_type_of(gpointer object) {
    return G_OBJECT_TYPE(object);
}

/// What a screen reader says for a control whose text is not specific enough.
static inline void pvm_set_accessible_label(GtkWidget *widget, const char *label) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
}

static inline gboolean pvm_protect_memory(void) {
    return prctl(PR_SET_DUMPABLE, 0, 0, 0, 0) == 0;
}

// MARK: TLS

/// Uppercase hex SHA-256 of the DER leaf certificate, or NULL. Free with g_free.
static inline char *pvm_certificate_sha256(GTlsCertificate *certificate) {
    GByteArray *der = NULL;
    g_object_get(certificate, "certificate", &der, NULL);
    if (!der) return NULL;
    char *digest = g_compute_checksum_for_data(G_CHECKSUM_SHA256, der->data, der->len);
    g_byte_array_unref(der);
    char *upper = digest ? g_ascii_strup(digest, -1) : NULL;
    g_free(digest);
    return upper;
}

/// glib-networking does not check the certificate again when it resumes an
/// earlier TLS session. Turn resumption off, so every connection is checked.
static inline void pvm_disable_tls_resumption(GIOStream *stream) {
    if (G_IS_TLS_CONNECTION(stream) &&
        g_object_class_find_property(G_OBJECT_GET_CLASS(stream), "session-resumption-enabled")) {
        g_object_set(stream, "session-resumption-enabled", FALSE, NULL);
    }
}

static inline GTlsConnection *pvm_as_tls_connection(GIOStream *stream) {
    return G_IS_TLS_CONNECTION(stream) ? G_TLS_CONNECTION(stream) : NULL;
}

static inline gboolean pvm_error_is_cancelled(const GError *error) {
    return g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED);
}

static inline gboolean pvm_error_is_tls(const GError *error) {
    return error && error->domain == G_TLS_ERROR;
}

static inline void pvm_disable_soup_auth(SoupSession *session) {
    soup_session_remove_feature_by_type(session, SOUP_TYPE_AUTH_MANAGER);
}

/// Without this, a small compressed answer could unpack to a huge one.
static inline void pvm_disable_soup_decompression(SoupSession *session) {
    soup_session_remove_feature_by_type(session, SOUP_TYPE_CONTENT_DECODER);
}

static inline void pvm_disconnect_signals(gpointer object, gpointer data) {
    g_signal_handlers_disconnect_by_data(object, data);
}

// MARK: Lock and sleep signals

/// Asks logind to wait for this app before sleeping. Returns a file descriptor
/// that holds sleep back until it is closed, or -1.
static inline int pvm_delay_sleep(GDBusConnection *bus) {
    GUnixFDList *descriptors = NULL;
    GVariant *reply = g_dbus_connection_call_with_unix_fd_list_sync(
        bus, "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "Inhibit",
        g_variant_new("(ssss)", "sleep", "ProxVM Manager", "Close the Proxmox session before sleep", "delay"),
        G_VARIANT_TYPE("(h)"), G_DBUS_CALL_FLAGS_NONE, 2000, NULL, &descriptors, NULL, NULL);
    if (!reply) return -1;
    gint32 index = -1;
    g_variant_get(reply, "(h)", &index);
    int descriptor = descriptors ? g_unix_fd_list_get(descriptors, index, NULL) : -1;
    g_clear_object(&descriptors);
    g_variant_unref(reply);
    return descriptor;
}

/// Whether a logind session belongs to this user. When that cannot be found
/// out, the answer is yes, so a lock is never missed.
static inline gboolean pvm_is_own_session(GDBusConnection *bus, const char *path) {
    GVariant *reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.login1", path, "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", "org.freedesktop.login1.Session", "User"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    if (!reply) return TRUE;
    gboolean own = TRUE;
    GVariant *user = NULL;
    g_variant_get(reply, "(v)", &user);
    if (user && g_variant_is_of_type(user, G_VARIANT_TYPE("(uo)"))) {
        guint32 uid = 0;
        g_variant_get(user, "(uo)", &uid, NULL);
        own = uid == getuid();
    }
    if (user) g_variant_unref(user);
    g_variant_unref(reply);
    return own;
}

/// The value of a signal whose only parameter is a boolean, otherwise FALSE.
static inline gboolean pvm_signal_flag(GVariant *parameters) {
    gboolean value = FALSE;
    if (g_variant_is_of_type(parameters, G_VARIANT_TYPE("(b)"))) g_variant_get(parameters, "(b)", &value);
    return value;
}

/// Whether a PropertiesChanged signal says that the session is no longer the one
/// on screen, as when another user is switched to.
static inline gboolean pvm_signal_deactivates_session(GVariant *parameters) {
    gboolean active = TRUE;
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sa{sv}as)"))) return FALSE;
    GVariant *changed = g_variant_get_child_value(parameters, 1);
    g_variant_lookup(changed, "Active", "b", &active);
    g_variant_unref(changed);
    return !active;
}

static inline gboolean pvm_has_name_owner(GDBusConnection *bus, const char *name) {
    GVariant *reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
        g_variant_new("(s)", name), G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    if (!reply) return FALSE;
    gboolean owned = FALSE;
    g_variant_get(reply, "(b)", &owned);
    g_variant_unref(reply);
    return owned;
}

/// Whether a PropertiesChanged signal sets LockedHint to TRUE.
static inline gboolean pvm_signal_locks_session(GVariant *parameters) {
    gboolean locked = FALSE;
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sa{sv}as)"))) return FALSE;
    GVariant *changed = g_variant_get_child_value(parameters, 1);
    g_variant_lookup(changed, "LockedHint", "b", &locked);
    g_variant_unref(changed);
    return locked;
}
