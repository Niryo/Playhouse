#include <webkit/webkit.h>

static inline gboolean ph_artifact_web_policy(
    WebKitWebView *view, WebKitPolicyDecision *decision, WebKitPolicyDecisionType type, gpointer state
) {
    if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) return FALSE;
    if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION && GPOINTER_TO_INT(g_object_get_data(G_OBJECT(view), "ph-initial-load"))) {
        WebKitNavigationAction *action = webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(decision));
        const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
        g_object_set_data(G_OBJECT(view), "ph-initial-load", NULL);
        if (g_strcmp0(uri, "about:blank") == 0) return FALSE;
    }
    webkit_policy_decision_ignore(decision);
    return TRUE;
}

static inline GtkWidget *ph_artifact_html_view(const char *html) {
    WebKitNetworkSession *session = webkit_network_session_new_ephemeral();
    GtkWidget *widget = GTK_WIDGET(g_object_new(WEBKIT_TYPE_WEB_VIEW, "network-session", session, NULL));
    g_object_unref(session);
    WebKitWebView *view = WEBKIT_WEB_VIEW(widget);
    WebKitSettings *settings = webkit_web_view_get_settings(view);
    webkit_settings_set_enable_javascript(settings, FALSE);
    webkit_settings_set_enable_html5_local_storage(settings, FALSE);
    g_object_set_data(G_OBJECT(view), "ph-initial-load", GINT_TO_POINTER(TRUE));
    g_signal_connect(view, "decide-policy", G_CALLBACK(ph_artifact_web_policy), NULL);
    webkit_web_view_load_html(view, html, NULL);
    return widget;
}
