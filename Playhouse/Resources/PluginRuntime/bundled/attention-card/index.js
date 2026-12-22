// The count of Attention items on the user's turn for this mission, on its task card.
// The Attention plugin writes `cards` into this plugin's state: {taskID: {n, items: [{k, t, r, u, turn}], links}}.
function AttentionCount() {
  var props = Playhouse.useProps();
  var task = props.task || {};
  var cards = (props.state && props.state.cards) || {};
  var card = cards[task.id];
  if (!card || !card.n) return null;
  var mine = card.items.filter(function (it) { return it.turn === "mine"; });
  var items = [mine.map(function (it, i) {
    return { id: "item-" + i, title: it.r + ": " + it.t, icon: "arrow.up.right.square", disabled: !it.u, testID: "attention-card-item-" + i };
  })];
  var onMenu = function (id) {
    var it = mine[Number(String(id).replace("item-", ""))];
    if (it && it.u) return Playhouse.ui.openURL(it.u);
    return null;
  };
  return h(Menu, { text: "\u25CF " + card.n, textSize: 11, textWeight: "semibold", color: "red", indicator: false,
    label: "Attention", help: card.n + (card.n === 1 ? " item needs you" : " items need you"), items: items, onMenu: onMenu,
    testID: "attention-card-" + task.id });
}

Playhouse.render(h(AttentionCount));
