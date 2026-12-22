// "Linked items" in the task sidebar: the Attention items, pull requests and jira tasks of this mission.
// The Attention plugin writes `cards` into this plugin's state: {taskID: {n, items, links}}.
function Row(props) {
  var it = props.item;
  var mine = it.turn === "mine";
  return h(Stack, { axis: "h", spacing: 6, align: "center", fillWidth: true, paddingY: 2, testID: props.testID },
    h(Icon, { name: mine ? "bell.fill" : props.icon || "hourglass", size: 11, color: mine ? "red" : "secondary" }),
    h(Stack, { spacing: 1, align: "leading", fillWidth: true },
      h(Text, { size: 12, lineLimit: 1 }, it.t),
      h(Text, { size: 10.5, color: "secondary", lineLimit: 1 }, props.subtitle)),
    it.u ? h(Button, { style: "borderless", controlSize: "small", testID: props.testID + "-open", help: "Open",
      onPress: function () { return Playhouse.ui.openURL(it.u); } }, h(Icon, { name: "arrow.up.right.square", size: 11 })) : null);
}

function LinkedItems() {
  var props = Playhouse.useProps();
  if (props.sidebar && props.sidebar.collapsed) return null;
  var task = props.task || {};
  var card = ((props.state && props.state.cards) || {})[task.id];
  if (!card || (!card.items.length && !card.links.length)) {
    return h(Text, { size: 11, color: "tertiary", testID: "linked-empty" }, "No linked items.");
  }
  return h(Stack, { spacing: 4, align: "leading", fillWidth: true, testID: "linked-items" },
    card.items.map(function (it, i) {
      return h(Row, { key: it.k, item: it, testID: "linked-item-" + i,
        subtitle: it.r + (it.turn === "mine" ? "" : " \u00b7 waits for others") + (it.ask ? " \u00b7 ask again" : "") + (it.unsure ? " \u00b7 not sure" : "") });
    }),
    card.links.length ? h(Text, { size: 10.5, weight: "semibold", color: "tertiary", paddingTop: 4 }, "LINKS") : null,
    card.links.map(function (l, i) {
      return h(Row, { key: l.k, item: { t: l.t, u: l.u, turn: "link" }, icon: l.kind === "pr" ? "arrow.triangle.pull" : "checklist",
        testID: "linked-link-" + i, subtitle: (l.kind === "pr" ? "Pull request" : "Jira task") + (l.st ? " \u00b7 " + l.st : "") });
    }));
}

Playhouse.render(h(LinkedItems));
