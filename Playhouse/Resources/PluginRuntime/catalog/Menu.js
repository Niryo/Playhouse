// Menu: a borderless pull-down menu labelled by an SF Symbol. Its items come
// in groups with a separator between them; choosing one calls onMenu with its id.
// A disabled item is dimmed and can't be chosen; an item's icon leads its title.
// A text label with an indicator draws in the window's tint with a small chevron,
// as the composer's provider picker does.
function Demo() {
  var chosen = React.useState("none");
  var items = [
    [{ id: "edit", title: "Edit…", icon: "pencil", help: "Edit the item", testID: "menu-edit" }, { id: "reveal", title: "Reveal in Finder", testID: "menu-reveal" }, { id: "busy", title: "Run Now", disabled: true, help: "Already running", testID: "menu-disabled" }],
    [],
    [{ id: "delete", title: "Delete…", destructive: true, help: "Delete the item", testID: "menu-delete" }]
  ];
  return h(Stack, { axis: "h", spacing: 10 },
    h(Menu, { icon: "ellipsis", size: 13, weight: "semibold", items: items, width: 24, height: 24, testID: "menu-demo", label: "Actions", help: "More actions", onMenu: chosen[1] }),
    h(Text, { size: 11, color: "secondary", testID: "menu-chosen" }, "Chosen: ", chosen[0]),
    h(Menu, { text: "Codex", textSize: 12, textWeight: "medium", color: "secondary", indicator: true, testID: "menu-text", label: "Provider", help: "Choose the provider",
      items: [[{ id: "codex", title: "Codex", checked: true, testID: "menu-text-codex" }, { id: "claude", title: "Claude", testID: "menu-text-claude" }]], onMenu: chosen[1] }));
}

Playhouse.render(h(Demo));
