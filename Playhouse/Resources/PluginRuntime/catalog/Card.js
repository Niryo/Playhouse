// Card: the task item's surface. Clicking it calls onPress; right-click shows `menu` and calls onMenu
// with the item's id; `meter` (0...1) fills the leading edge; onHover is told as the pointer enters and
// leaves the whole card, without taking the clicks that press it. With `dragText` the card can be
// dragged, carrying that plain text (into the native chat's draft beside a page, for example).
function Demo() {
  var pressed = React.useState(0);
  var menu = React.useState("none");
  var hovering = React.useState(false);
  return h(Stack, { axis: "v", spacing: 10, align: "leading", width: 280 },
    h(Card, {
      testID: "card-demo", label: "Demo card", hint: "Press the card", fillWidth: true,
      meter: 0.6, meterLabel: "CPU 60%", meterTestID: "card-meter",
      menu: [
        { id: "rename", title: "Rename", icon: "pencil" },
        { id: "delete", title: "Delete", icon: "trash", destructive: true }
      ],
      onPress: function () { pressed[1](pressed[0] + 1); },
      onMenu: menu[1],
      onHover: function (isHovering) { hovering[1](isHovering === true || isHovering === "true"); }
    },
      h(Stack, { axis: "v", spacing: 6, align: "leading", passThrough: true },
        h(Text, { size: 13, weight: "semibold", color: "text" }, "Click or right-click me"),
        h(Text, { size: 10, color: "secondary" }, "Same short body."))),
    h(Card, { testID: "card-zero-padding", label: "Card without padding", fillWidth: true, padding: 0 },
      h(Stack, { axis: "v", spacing: 6, align: "leading", passThrough: true },
        h(Text, { size: 13, weight: "semibold", color: "text" }, "Click or right-click me"),
        h(Text, { size: 10, color: "secondary" }, "Same short body."))),
    h(Text, { size: 11, color: "secondary", testID: "card-pressed" }, "Pressed ", String(pressed[0]), " times"),
    h(Text, { size: 11, color: "secondary", testID: "card-menu" }, "Menu: ", menu[0]),
    h(Text, { size: 11, color: "secondary", testID: "card-hover" }, hovering[0] ? "Hover: hovering" : "Hover: idle"));
}

Playhouse.render(h(Demo));
