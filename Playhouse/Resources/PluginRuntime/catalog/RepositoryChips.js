// The task header's repository chips and the Add repository picker (the hint
// the GitHub button opens), composed in JavaScript from the same atoms the native
// RepositoryChipsView and RepositoryPickerView
// (Playhouse/Views/RepositoryChipsView.swift) use, from the same display models
// (Playhouse.props.repositoryChips and Playhouse.props.repositoryPicker). The
// header presents the picker as a popover; here it shows in a panel under the
// chips, and the GitHub button shows and hides it. A readout names the last action.
// The demo keeps the chips, whether the +N button's list is open, the search
// text, the highlighted row and what the keyboard highlights in it (the row,
// its Replace or its Add button).

// Children of a row are siblings in an array, so each needs a key.
function keyed(element, index) {
  return element && React.cloneElement(element, { key: element.key != null ? element.key : String(index) });
}

// A pull request's link inside its chip, right of the name: the merge icon
// colored by its state (green open, purple merged, grey closed) and its number.
function PullRequestLink(props) {
  var link = props.link, color = link.state === "merged" ? "purple" : link.state === "closed" ? "secondary" : "green";
  return h(Link, {
    url: link.url, testID: props.prefix + "task-header-pr-link-" + link.number, label: "Pull request #" + link.number, value: link.state,
    help: "Open pull request #" + link.number + " of " + link.repository + " on GitHub · " + link.state
  }, h(Stack, { axis: "h", spacing: 4, paddingY: 7, paddingLeading: 1, paddingTrailing: 7 },
    h(Icon, { name: "arrow.triangle.merge", size: 11, weight: "semibold", color: color }),
    h(Text, { size: 13, weight: "semibold", design: "monospaced", color: "primary", lineLimit: 1 }, "#" + link.number)));
}

// One chip per repository, however many worktrees it has: its name, then a
// link per pull request of all its worktrees.
function Chip(props) {
  var model = props.model, chip = props.chip, on = props.on, prefix = model.prefix, name = chip.name;
  var count = chip.worktreeCount || 1;
  var row = [h(Button, {
    key: "settings", disabled: model.readOnly, testID: prefix + "conversation-repository-badge-" + name,
    help: "Edit repository settings for " + name, padding: 7, paddingX: 5.5, onPress: function () { on.edit(chip.path); }
  }, h(Stack, { axis: "h", spacing: 6 },
    h(Icon, { name: "arrow.triangle.branch", size: 11, weight: "semibold", color: model.accent }),
    h(Text, { size: 13, weight: "semibold", color: "primary", lineLimit: 1 }, name)))];
  (chip.pullRequests || []).forEach(function (link) { row.push(h(PullRequestLink, { key: link.url, link: link, prefix: prefix })); });
  return h(Overlay, { align: "topTrailing", offsetX: 6, offsetY: -6 },
    h(Panel, {
      fill: "primary", fillOpacity: 0.08, capsule: true, stroke: "primary", strokeOpacity: 0.14, padding: 0,
      testID: prefix + "conversation-repository-chip-" + name
    }, h(Stack, { axis: "h", spacing: 0 }, row)),
    model.readOnly ? null : h(Button, {
      testID: prefix + "remove-conversation-repository-" + name, label: "Remove " + name,
      help: count > 1 ? "Remove " + name + " and its " + count + " worktrees from this task" : "Remove " + name + " from this task",
      onPress: function () { on.remove(chip.path); }
    }, h(Panel, { fill: "panel", fillOpacity: 1, capsule: true, stroke: "primary", strokeOpacity: 0.16, width: 20, height: 20, padding: 0 },
      h(Icon, { name: "xmark", size: 9, weight: "bold", color: "secondary" }))));
}

// The +N button past maxVisible chips, and the popover listing the rest.
function Overflow(props) {
  var model = props.model, on = props.on, prefix = model.prefix, hidden = props.hidden;
  var names = hidden.map(function (chip) { return chip.name; }).join(", ");
  return h(Popover, { isPresented: model.overflowOpen, arrowEdge: "bottom", inset: 12, testID: prefix + "conversation-repository-overflow-popover", onDismiss: on.dismissOverflow },
    h(Button, {
      testID: prefix + "conversation-repository-overflow-button", label: hidden.length + " more " + (hidden.length === 1 ? "repository" : "repositories"), value: names,
      help: "Show the other repositories: " + names, onPress: on.toggleOverflow
    }, h(Panel, { fill: "primary", fillOpacity: 0.08, capsule: true, stroke: "primary", strokeOpacity: 0.14, height: 28, padding: 0 },
      h(Text, { size: 13, weight: "semibold", color: "primary", paddingX: 10 }, "+" + hidden.length))),
    // The top and trailing inset leave room for each chip's remove badge.
    h(Stack, { axis: "v", spacing: 12, align: "leading", paddingTop: 6, paddingTrailing: 6, testID: prefix + "conversation-repository-overflow-list" },
      hidden.map(function (chip) { return h(Chip, { key: chip.path, model: model, chip: chip, on: on }); })));
}

function Chips(props) {
  var model = props.model, on = props.on, prefix = model.prefix;
  var limit = model.maxVisible == null ? 3 : model.maxVisible;
  var children = model.chips.slice(0, limit).map(function (chip) { return h(Chip, { key: chip.path, model: model, chip: chip, on: on }); });
  var hidden = model.chips.slice(limit);
  if (hidden.length > 0) children.push(h(Overflow, { key: "more", model: model, hidden: hidden, on: on }));
  children.push(h(Button, {
    key: "add", disabled: model.readOnly, testID: prefix + "add-conversation-repository-button",
    label: "Add repository", help: "Add a repository", onPress: on.add
  }, h(Overlay, { align: "bottomTrailing", offsetX: 2, offsetY: 1 },
    h(Panel, { fillOpacity: 0.07, capsule: true, width: 28, height: 28, padding: 0 },
      h(Icon, { asset: "GitHubMark", color: "primary", width: 16, height: 16 })),
    h(Panel, { fill: "panel", fillOpacity: 1, capsule: true, stroke: "primary", strokeOpacity: 0.20, width: 12, height: 12, padding: 0 },
      h(Icon, { name: "plus", size: 7, weight: "bold", color: "primary" })))));
  return h(Stack, { axis: "h", spacing: 10 }, children);
}

function ChooseParentButton(props) {
  var model = props.model;
  return h(Button, {
    style: "automatic", disabled: model.isChoosingParent, testID: model.prefix + "choose-repository-suggestion-parent-button",
    help: props.help, onPress: props.onPress
  }, h(Text, { size: 10, color: "secondary" }, props.title));
}

// Where an arrow moves the keyboard, as RepositoryPickerModel.keyboardMove: Up
// and Down highlight a row, Right and Left step through its Replace and Add.
function keyboardMove(direction, highlighted, target, count, canReplace) {
  if (count === 0) return { highlighted: highlighted, target: target };
  if (direction === "down") return { highlighted: Math.min(highlighted + 1, count - 1), target: "row" };
  if (direction === "up") return { highlighted: Math.max(highlighted - 1, 0), target: "row" };
  var targets = canReplace ? ["row", "replace", "add"] : ["row", "add"];
  var current = Math.max(targets.indexOf(target || "row"), 0);
  var next = direction === "right" ? Math.min(current + 1, targets.length - 1) : Math.max(current - 1, 0);
  return { highlighted: highlighted, target: targets[next] };
}

function Picker(props) {
  var model = props.model, on = props.on, prefix = model.prefix;
  var children = [];
  if (model.parentFolder != null) {
    children.push(h(Stack, { axis: "h", spacing: 5 },
      h(Text, {
        size: 10, color: "secondary", lineLimit: 1, truncation: "middle",
        testID: prefix + "conversation-repository-suggestion-parent", help: model.parentFolder
      }, "Suggestions from " + model.parentFolder),
      h(Spacer, { minLength: 0 }),
      h(ChooseParentButton, { model: model, title: "Change…", help: "Choose a different repository suggestion folder", onPress: on.chooseParent })));
  } else {
    children.push(h(Text, { size: 10, color: "secondary" }, "Choose a parent folder to find Git repositories."));
    children.push(h(ChooseParentButton, { model: model, title: "Choose suggestion folder…", help: "Choose a folder to find repository suggestions", onPress: on.chooseParent }));
  }
  children.push(h(TextField, {
    text: model.search, placeholder: model.placeholder, autoFocus: model.focusesSearch,
    testID: prefix + "conversation-repository-search", onChange: on.search,
    onSubmit: model.canSubmit ? on.submit : undefined,
    onArrow: model.repositories.length > 0 ? on.arrow : undefined,
    // Left and Right move the caret until an arrow moves the keyboard into the list.
    horizontalArrows: model.keyboardTarget != null
  }));
  if (model.listing === "recent") {
    children.push(h(Text, { size: 10, weight: "semibold", color: "secondary", testID: prefix + "conversation-repository-recent-header" }, "Recent"));
  }
  if (model.showsList) {
    if (model.repositories.length === 0) {
      children.push(h(Text, { size: 10, color: "secondary", testID: prefix + "conversation-repository-empty" }, "No matching repositories."));
    } else {
      children.push(h(Scroll, {
        spacing: 2, lazy: true, width: 280, height: model.listHeight,
        testID: prefix + "conversation-repository-list"
      }, model.repositories.map(function (repository, index) {
        var id = prefix + "conversation-repository-" + model.listing + "-" + repository.name;
        var highlighted = index === model.highlighted;
        // The keyboard's row shows its buttons without the pointer, and its highlighted button.
        var target = highlighted ? model.keyboardTarget : null;
        // The inset keeps the buttons clear of the list's overlay scroller.
        return h(Overlay, { key: repository.path, align: "trailing", offsetX: -16, revealOnHover: target == null },
          h(Button, { testID: id, help: "Add " + repository.name + " alongside the selected repositories", onPress: function () { on.select(repository.path); } },
            h(Panel, { fill: "accent", fillOpacity: highlighted ? 0.16 : 0, cornerRadius: 5, fillWidth: true, padding: 7 },
              // The spacer keeps the text clear of the buttons the hover reveals.
              h(Stack, { axis: "h", spacing: 0 },
                h(Stack, { axis: "v", spacing: 2, align: "leading" },
                  h(Text, { size: 11, weight: "medium" }, repository.name),
                  h(Text, { size: 9, color: "secondary", lineLimit: 1 }, repository.path)),
                h(Spacer, { minLength: 64 })))),
          h(Stack, { axis: "h", spacing: 2 },
            model.canReplace ? h(Button, {
              emphasis: 4, selected: target === "replace",
              testID: id + "-replace", label: "Replace with " + repository.name,
              help: "Replace the selected repositories with " + repository.name,
              onPress: function () { on.replace(repository.path); }
            }, h(Icon, { name: "repeat", size: 11, weight: "semibold", color: target === "replace" ? "accent" : "secondary" })) : null,
            h(Button, {
              emphasis: 4, selected: target === "add",
              testID: id + "-add", label: "Add " + repository.name,
              help: "Add " + repository.name + " alongside the selected repositories",
              onPress: function () { on.select(repository.path); }
            }, h(Icon, { name: "plus", size: 11, weight: "semibold", color: target === "add" ? "accent" : "secondary" }))));
      })));
    }
  }
  return h(Stack, { axis: "v", spacing: 8, align: "leading", group: true, width: 280, padding: 12, testID: prefix + "conversation-repository-picker" },
    children.map(keyed));
}

function Demo() {
  var chipsSample = Playhouse.props.repositoryChips, pickerSample = Playhouse.props.repositoryPicker;
  var chips = React.useState(chipsSample.chips);
  var open = React.useState(true);
  var search = React.useState(pickerSample.search);
  var highlighted = React.useState(pickerSample.highlighted);
  var keyboardTarget = React.useState(pickerSample.keyboardTarget || null);
  var overflowOpen = React.useState(!!chipsSample.overflowOpen);
  var last = React.useState("none");
  var chipsModel = Object.assign({}, chipsSample, { chips: chips[0], overflowOpen: overflowOpen[0] });
  // As in the task header, rows offer Replace only while repositories are attached.
  var pickerModel = Object.assign({}, pickerSample, {
    search: search[0], highlighted: highlighted[0], keyboardTarget: keyboardTarget[0],
    canReplace: pickerSample.canReplace && chips[0].length > 0
  });
  // A chip's actions name its repository's path.
  function named(path, list) {
    var found = list.filter(function (each) { return each.path === path; })[0];
    return found ? found.name : path;
  }
  var on = {
    edit: function (path) { overflowOpen[1](false); last[1]("edit " + named(path, chips[0])); },
    remove: function (path) {
      chips[1](chips[0].filter(function (chip) { return chip.path !== path; }));
      last[1]("remove " + named(path, chips[0]));
    },
    add: function () { open[1](!open[0]); last[1](open[0] ? "close picker" : "open picker"); },
    toggleOverflow: function () { overflowOpen[1](!overflowOpen[0]); last[1](overflowOpen[0] ? "close more" : "open more"); },
    // Closing the list from a listed chip also dismisses its popover, which changes nothing then.
    dismissOverflow: function () { if (!overflowOpen[0]) return; overflowOpen[1](false); last[1]("close more"); },
    chooseParent: function () { last[1]("choose folder"); },
    search: function (text) { search[1](text); highlighted[1](0); keyboardTarget[1](null); last[1]("search " + text); },
    arrow: function (direction) {
      var move = keyboardMove(direction, highlighted[0], keyboardTarget[0], pickerModel.repositories.length, pickerModel.canReplace);
      highlighted[1](move.highlighted);
      keyboardTarget[1](move.target);
      last[1](direction);
    },
    submit: function () {
      var repository = pickerModel.repositories[highlighted[0]];
      var verb = keyboardTarget[0] === "replace" && pickerModel.canReplace ? "replace " : "submit ";
      open[1](false);
      last[1](verb + (repository ? repository.name : "saved"));
    },
    select: function (path) { open[1](false); last[1]("select " + named(path, pickerModel.repositories)); },
    replace: function (path) { open[1](false); last[1]("replace " + named(path, pickerModel.repositories)); }
  };
  return h(Stack, { axis: "v", spacing: 12, align: "leading" },
    h(Text, { size: 11, color: "secondary", testID: "js-last-action" }, "Last: ", last[0]),
    h(Chips, { model: chipsModel, on: on }),
    open[0] ? h(Panel, { fill: "window", fillOpacity: 1, cornerRadius: 10, stroke: "primary", strokeOpacity: 0.12, padding: 0, testID: "js-repository-picker-panel" },
      h(Picker, { model: pickerModel, on: on })) : null);
}

Playhouse.render(h(Demo));
