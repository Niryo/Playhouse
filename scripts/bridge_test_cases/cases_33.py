"""Suggested next prompts: Claude's own, Codex's inline tag, Playhouse's minimal fallback call, and the setting."""
from test_bridge_support import *
from test_bridge_support import __file__


class BridgeTestCases33:
    NATIVE_SUGGESTION = "Run the fixture tests next"
    INLINE_SUGGESTION = "Add a regression test for this"
    GENERATED_SUGGESTION = "Show me the generated diff"

    def suggestion(self, task_id, environment):
        return self.assert_success(self.call_cli("conversation", "suggestion", task_id, extra_environment=environment)[0])

    def wait_for_suggestion(self, task_id, environment, timeout=30):
        return self.wait_for(lambda: self.suggestion(task_id, environment),
                             "The finished turn should get a suggested next prompt.", timeout=timeout)

    def claude_turns(self, environment):
        history = Path(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] + ".history")
        return json.loads(history.read_text(encoding="utf-8"))["turns"] if history.is_file() else []

    def minimal_calls(self, executable):
        return self.jsonl(f"{executable}.minimal-calls")

    def assert_no_tag(self, task_id, environment):
        history = self.assert_success(self.call_cli("conversation", "history", task_id, extra_environment=environment)[0])
        for message in history["messages"]:
            self.assertNotIn("<next-prompt>", message["text"], "The suggestion tag never reaches the transcript.")
        return history

    # case-contract: test_prompt_suggestion_claude_native | A Claude task's turn launches Claude Code with --prompt-suggestions, and the prompt_suggestion Claude Code reports a moment after the turn's result becomes the task's suggested next prompt, with source native and the finished turn's ID, without any fallback call. `conversation suggestion --send` sends exactly that text as the next user message through the normal send path, and the next turn's own suggestion replaces it under the new turn's ID. A draft and an unsent comment saved before `--send` stay the task's saved prompt and pending comment and are not sent with the suggestion, and a typed `conversation send` replaces the suggestion it answered with its own turn's. In the visible UI the suggestion shows as a chip above the composer once the turn ends and stays while the user types and leaves an unsent comment; clicking it sends only the suggestion as the user's message and leaves the typed text in the composer and the comment unsent, the chip is gone while that turn runs, and sending the typed text afterwards sends the comment with it and clears the next chip too.
    def test_prompt_suggestion_claude_native(self):
        environment = self.install_claude_fixture("claude-fixture-suggestions")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        task = self.create_task(title="Claude suggestions", provider="claude")
        self.assertIsNone(self.suggestion(task["id"], environment), "A new task has no suggestion.")

        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "Tell me a very short dog story.",
                                          extra_environment=environment)[0])
        first = self.wait_for_suggestion(task["id"], environment)
        self.assertEqual((first["text"], first["source"]), (self.NATIVE_SUGGESTION, "native"), first)
        self.assertTrue(first["turnID"], first)
        self.assertIn("--prompt-suggestions", self.claude_turns(environment)[0]["arguments"], "The turn asks Claude Code for suggestions.")
        self.assertEqual(self.minimal_calls(executable), [], "A native suggestion needs no fallback call.")

        # A draft the user typed stays as it is when the suggestion goes instead.
        self.assert_success(self.call_cli("task", "draft", task["id"], "--text", "My own follow-up")[0])
        # So does an unsent comment: the suggestion goes alone.
        comment = [{"id": "33333333-3333-3333-3333-333333333333", "messageID": "assistant-message", "blockID": 0,
                    "startOffset": 0, "endBlockID": 0, "endOffset": 4, "text": "Once", "comment": "Unsent note", "pending": True}]
        self.assertEqual(self.assert_success(self.call_cli("task", "comments", task["id"], "--json", json.dumps(comment))[0])
                         ["pendingCommentCount"], 1)
        sent = self.assert_success(self.call_cli("conversation", "suggestion", task["id"], "--send", extra_environment=environment)[0])
        users = [message["text"] for message in sent["messages"] if message["role"] == "user"
                 and not message["text"].startswith("Playhouse internal outcome nudge")]
        self.assertEqual(users[-1], self.NATIVE_SUGGESTION, "The suggestion is sent as the user's next message.")
        self.assertTrue(any(turn.get("userText", "").endswith(self.NATIVE_SUGGESTION) for turn in self.claude_turns(environment)),
                        "The suggestion reaches Claude Code.")
        self.assertFalse(any("My own follow-up" in turn.get("userText", "") for turn in self.claude_turns(environment)),
                         "The draft is not sent with the suggestion.")
        self.assertFalse(any("Unsent note" in turn.get("userText", "") or "playhouse-comment-context" in turn.get("userText", "")
                             for turn in self.claude_turns(environment)), "The unsent comment is not sent with the suggestion.")
        after_send = self.assert_success(self.call_cli("task", "get", task["id"])[0])
        self.assertEqual(after_send["savedPrompt"], "My own follow-up", "The typed draft survives sending the suggestion.")
        self.assertEqual(after_send["pendingCommentCount"], 1, "The unsent comment stays pending after the suggestion goes.")
        self.assert_success(self.call_cli("task", "comments", task["id"], "--json", "[]")[0])
        second = self.wait_for(lambda: (lambda value: value if value and value["turnID"] != first["turnID"] else None)(
            self.suggestion(task["id"], environment)), "The next turn gets its own suggestion.", timeout=30)
        self.assertEqual((second["source"], second["text"]), ("native", self.NATIVE_SUGGESTION), second)

        # A typed send answers the suggestion too: the one it replied to is gone.
        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "My own follow-up",
                                          extra_environment=environment)[0])
        third = self.wait_for(lambda: (lambda value: value if value and value["turnID"] != second["turnID"] else None)(
            self.suggestion(task["id"], environment)), "A typed send replaces the suggestion it answered.", timeout=30)
        self.assertEqual(third["source"], "native", third)

    # case-contract: test_prompt_suggestion_edit_into_draft | `conversation suggestion --edit` puts the task's suggested next prompt in the composer draft without sending it: with no draft the task's saved prompt becomes the suggestion's text as an unsent draft, no turn starts and the suggestion stays. With a typed draft `--edit` fails with draft_exists and leaves the draft as it was, and `--edit --replace-draft` replaces the draft's text with the suggestion and keeps its image. With no suggestion `--edit` fails with no_suggestion, and an unknown task is rejected. Editing is Playhouse-owned and provider neutral (the suggestion and the draft are stored the same way for every provider), so one representative provider (Claude) covers it. In the visible UI the chip has an edit button beside its send arrow. With an empty composer clicking it puts the suggestion in the composer without sending it, and the draft is saved. With typed text it first asks whether to replace the draft: Keep Draft leaves the typed text, and Replace puts the suggestion in the composer and saves it as the draft. Nothing is sent until the user changes the text and sends it, which sends the edited text as the user's message.
    def test_prompt_suggestion_edit_into_draft(self):
        environment = self.install_claude_fixture("claude-fixture-suggestion-edit")
        task = self.create_task(title="Edit a suggestion", provider="claude")
        self.assert_failure(self.call_cli("conversation", "suggestion", task["id"], "--edit", expected_status=1,
                                          extra_environment=environment)[0], "no_suggestion")
        self.assert_failure(self.call_cli("conversation", "suggestion", str(uuid.uuid4()), "--edit", expected_status=3,
                                          extra_environment=environment)[0], "not_found")

        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "Tell me a very short dog story.",
                                          extra_environment=environment)[0])
        suggestion = self.wait_for_suggestion(task["id"], environment)
        turns_before = len(self.claude_turns(environment))
        # The task's creation prompt is still its draft, so the edit asks first; clear it.
        self.assert_failure(self.call_cli("conversation", "suggestion", task["id"], "--edit", expected_status=1,
                                          extra_environment=environment)[0], "draft_exists")
        status_before = self.assert_success(self.call_cli("task", "draft", task["id"], "--text", "")[0])["status"]

        # With no draft the suggestion becomes the draft, and nothing is sent.
        edited = self.assert_success(self.call_cli("conversation", "suggestion", task["id"], "--edit",
                                                   extra_environment=environment)[0])
        self.assertEqual((edited["savedPrompt"], edited["hasUnsentDraft"]), (self.NATIVE_SUGGESTION, True), edited)
        stored = self.assert_success(self.call_cli("task", "get", task["id"])[0])
        self.assertEqual((stored["savedPrompt"], stored["hasUnsentDraft"]), (self.NATIVE_SUGGESTION, True),
                         "The edited suggestion persists as the task's draft.")
        self.assertEqual(stored["status"], status_before, "Editing a suggestion starts no turn.")
        time.sleep(1)
        self.assertEqual(len(self.claude_turns(environment)), turns_before, "Editing a suggestion sends nothing to Claude Code.")
        self.assertEqual(self.suggestion(task["id"], environment), suggestion, "The suggestion stays until the next send.")

        # A typed draft is replaced only when asked to; its image stays.
        image = self.data_directory / "suggestion-edit-tiny.png"
        image.write_bytes(bytes.fromhex("89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000b49444154789c636000020000050001a5f645400000000049454e44ae426082"))
        self.assert_success(self.call_cli("task", "draft", task["id"], "--text", "My own follow-up", "--image", str(image))[0])
        self.assert_failure(self.call_cli("conversation", "suggestion", task["id"], "--edit", expected_status=1,
                                          extra_environment=environment)[0], "draft_exists")
        kept = self.assert_success(self.call_cli("task", "get", task["id"])[0])
        self.assertEqual((kept["savedPrompt"], len(kept["draftImageDataURLs"])), ("My own follow-up", 1),
                         "A refused edit leaves the typed draft and its image.")
        replaced = self.assert_success(self.call_cli("conversation", "suggestion", task["id"], "--edit", "--replace-draft",
                                                     extra_environment=environment)[0])
        self.assertEqual(replaced["savedPrompt"], self.NATIVE_SUGGESTION, replaced)
        self.assertEqual(len(replaced["draftImageDataURLs"]), 1, "Replacing the draft's text keeps its image.")
        self.assertEqual(len(self.claude_turns(environment)), turns_before, "Replacing the draft sends nothing either.")
        self.assert_failure(self.call_cli("conversation", "suggestion", task["id"], "--edit", "--bogus", expected_status=2,
                                          extra_environment=environment)[0], "invalid_argument")

    # case-contract: test_prompt_suggestion_codex_missing_updates | A Codex update after dismissal leaves no chip. Failed, null and absent updates each yield one generated suggestion for the new turn.
    def test_prompt_suggestion_codex_missing_updates(self):
        environment = self.install_codex_fixture("codex-fixture-missing-updates-unique-turns-success")
        executable = environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        task_id = self.create_task(title="Missing updates", provider="codex")["id"]
        control = Path(executable + ".prediction-mode")

        def send(mode):
            control.write_text(mode)
            self.assert_success(self.call_cli("conversation", "send", task_id, "--message", "Check " + mode,
                                              extra_environment=environment)[0])

        send("hold")
        self.wait_for(Path(executable + ".held").exists, "The server acknowledged the request.")
        self.assert_success(self.call_cli("conversation", "suggestion", task_id, "--dismiss", extra_environment=environment)[0])
        control.unlink()
        self.wait_for(Path(executable + ".released").exists, "The dismissed turn received its late update.")
        time.sleep(2)  # several resolver polls, so a late store would show
        self.assertIsNone(self.suggestion(task_id, environment))
        turns = set()
        for mode in ("failed", "null", "absent"):
            send(mode)
            current = self.wait_for_suggestion(task_id, environment)
            self.assertEqual((current["text"], current["source"]), (self.GENERATED_SUGGESTION, "generated"))
            turns.add(current["turnID"])
        self.assertEqual(len(turns), 3)
        self.assertEqual(len(self.minimal_calls(executable)), 3)

    # case-contract: test_prompt_suggestion_codex_native | Codex receives one prediction request for the completed thread and turn without an inline rule. Only the first matching update becomes a native suggestion. The chip waits for a click before it sends the suggested text.
    def test_prompt_suggestion_codex_native(self):
        environment = self.install_codex_fixture("codex-fixture-native-suggestion-unique-turns-success")
        executable = environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        task_id = self.create_task(title="Codex prediction", provider="codex")["id"]
        self.assert_success(self.call_cli("conversation", "send", task_id, "--message", "Summarize the workspace.",
                                          extra_environment=environment)[0])
        first = self.wait_for_suggestion(task_id, environment)
        self.assertEqual((first["text"], first["source"]), (self.NATIVE_SUGGESTION, "native"))
        self.assertEqual(Path(executable + ".methods").read_text().splitlines().count("thread/prediction/request"), 1)
        self.assertNotIn("<next-prompt>", json.loads(Path(executable + ".history").read_text()).get("threadStartDeveloperInstructions") or "")
        self.assertEqual(self.minimal_calls(executable), [])
        self.assertFalse(any(m["text"] == self.NATIVE_SUGGESTION for m in self.assert_no_tag(task_id, environment)["messages"]))
        self.assert_success(self.call_cli("conversation", "suggestion", task_id, "--send", extra_environment=environment)[0])
        users = [m["text"] for m in self.assert_no_tag(task_id, environment)["messages"] if m["role"] == "user"]
        self.assertEqual(users.count(self.NATIVE_SUGGESTION), 1)

    # case-contract: test_prompt_suggestion_codex_inline | A legacy Codex answer carries a <next-prompt> tag without an instruction. When the server rejects prediction requests, Playhouse hides the tag from the stream and transcript and shows its text as an inline suggestion above the composer.
    def test_prompt_suggestion_codex_inline(self):
        environment = self.install_codex_fixture("codex-fixture-inline-suggestion-unique-turns-success")
        executable = environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        task = self.create_task(title="Codex suggestions", provider="codex")
        response, events = self.call_cli("conversation", "send", task["id"], "--message", "Summarize the workspace.",
                                         extra_environment=environment)
        self.assert_success(response)
        streamed = "".join(event["payload"].get("text") or "" for event in events if event["type"] == "text_delta")
        self.assertTrue(streamed.strip(), "The answer streams.")
        for hidden in ("<next", "next-prompt>", self.INLINE_SUGGESTION):
            self.assertNotIn(hidden, streamed, "The streamed answer never shows the suggestion tag.")
        suggestion = self.wait_for_suggestion(task["id"], environment)
        self.assertEqual((suggestion["text"], suggestion["source"]), (self.INLINE_SUGGESTION, "inline"), suggestion)
        saved = json.loads(Path(executable + ".history").read_text(encoding="utf-8"))
        instructions = saved.get("threadStartDeveloperInstructions") or ""
        self.assertNotIn("<next-prompt>", instructions)
        history = self.assert_no_tag(task["id"], environment)
        self.assertTrue(any(message["role"] == "assistant" for message in history["messages"]), history)
        self.assertEqual(self.minimal_calls(executable), [], "An inline suggestion needs no fallback call.")

    # case-contract: test_prompt_suggestion_generated_fallback_minimal_context | When a turn ends without its provider's own suggestion (a Codex answer with no tag, a Claude turn with no prompt_suggestion), Playhouse asks the provider's cheapest model once, and its answer becomes the suggestion with source generated. The call sends only the prompt-suggestion system prompt (a changed prompt-suggestion prompt is what it sends) and the agent's last message: on Codex an ephemeral, read-only thread in an empty folder whose base instructions are that prompt, on Codex's small model with no developer instructions, low effort, and the bare helper config an untitled task's title thread also uses: project docs, skill and app instructions, web search and the multi-agent, app, plugin and shell features turned off; on Claude Code a run on Haiku whose --system-prompt replaces Claude Code's own, with no tools, slash commands, setting sources or MCP servers, no appended instructions, settings or added folders, in an empty folder. The suggestion persists across a daemon restart. In the visible UI the generated suggestion shows as a chip above the composer.
    def test_prompt_suggestion_generated_fallback_minimal_context(self):
        codex_environment = self.install_codex_fixture("codex-fixture-generated-suggestion-unique-turns-success")
        codex = codex_environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        Path(codex + ".no-inline").touch()
        # A changed prompt is the one the call runs with.
        custom_prompt = "Guess the user's next short message to their coding agent. Reply with it alone, or NONE."
        self.assert_success(self.call_cli("settings", "set-prompt", "prompt-suggestion", "--text", custom_prompt)[0])
        codex_task = self.create_task(title="Codex fallback", provider="codex")
        self.assert_success(self.call_cli("conversation", "send", codex_task["id"], "--message", "Summarize the workspace.",
                                          extra_environment=codex_environment)[0])
        generated = self.wait_for_suggestion(codex_task["id"], codex_environment)
        self.assertEqual((generated["text"], generated["source"]), (self.GENERATED_SUGGESTION, "generated"), generated)
        calls = self.minimal_calls(codex)
        self.assertEqual(len(calls), 1, calls)
        start = calls[0]["threadStart"]
        prompts = {prompt["id"]: prompt for prompt in self.assert_success(self.call_cli("settings", "prompts")[0])["prompts"]}
        self.assertEqual(prompts["prompt-suggestion"]["text"], custom_prompt)
        self.assertEqual(start["baseInstructions"], custom_prompt, "Playhouse's (changed) prompt replaces Codex's own.")
        self.assertEqual((start["model"], calls[0]["model"]), ("gpt-6-luna", "gpt-6-luna"), "The call runs on Codex's small model.")
        self.assertIsNone(start.get("developerInstructions"), "No task instructions reach the call.")
        self.assertEqual((start["ephemeral"], start["sandbox"]), (True, "read-only"), start)
        self.assertEqual(Path(start["cwd"]).name, "playhouse-prompt-suggestion", "The call runs in an empty folder.")
        self.assertEqual(list(Path(start["cwd"]).iterdir()), [], "The call's folder holds no project instructions.")
        config = start["config"]
        self.assertEqual(config["project_doc_max_bytes"], 0, config)
        self.assertEqual(config["skills"], {"include_instructions": False}, config)
        for feature in ("shell_tool", "unified_exec", "hooks"):
            self.assertFalse(config["features"][feature], feature)
        self.assertEqual(config["web_search"], "disabled", config)
        for feature in ("apps", "plugins", "multi_agent"):
            self.assertFalse(config["features"][feature], feature)
        self.assertEqual(calls[0]["effort"], "low", calls[0])
        history = self.assert_no_tag(codex_task["id"], codex_environment)
        last_answer = [message["text"] for message in history["messages"] if message["role"] == "assistant"][-1]
        self.assertEqual(calls[0]["prompt"], "The assistant's last message:\n\n" + last_answer,
                         "The call's only input is the agent's last message.")

        claude_environment = self.install_claude_fixture("claude-fixture-generated-suggestion")
        claude = claude_environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        Path(claude + ".no-suggestion").touch()
        self.assert_success(self.call_cli("settings", "reset-prompt", "prompt-suggestion")[0])
        prompts = {prompt["id"]: prompt for prompt in self.assert_success(self.call_cli("settings", "prompts")[0])["prompts"]}
        claude_task = self.create_task(title="Claude fallback", provider="claude")
        self.assert_success(self.call_cli("conversation", "send", claude_task["id"], "--message", "Tell me a very short dog story.",
                                          extra_environment=claude_environment)[0])
        generated = self.wait_for_suggestion(claude_task["id"], claude_environment)
        self.assertEqual((generated["text"], generated["source"]), (self.GENERATED_SUGGESTION, "generated"), generated)
        calls = self.minimal_calls(claude)
        self.assertEqual(len(calls), 1, calls)
        arguments = calls[0]["arguments"]
        self.assertEqual(calls[0]["systemPrompt"], prompts["prompt-suggestion"]["text"])
        self.assertEqual(calls[0]["model"], "haiku")
        for flag, value in (("--tools", ""), ("--setting-sources", "")):
            self.assertEqual(arguments[arguments.index(flag) + 1], value, arguments)
        for flag in ("--disable-slash-commands", "--strict-mcp-config", "--exclude-dynamic-system-prompt-sections", "--no-session-persistence"):
            self.assertIn(flag, arguments)
        for flag in ("--append-system-prompt", "--settings", "--add-dir", "--mcp-config", "--prompt-suggestions"):
            self.assertNotIn(flag, arguments, "The minimal call loads nothing of the task's.")
        self.assertEqual(Path(calls[0]["cwd"]).name, "playhouse-prompt-suggestion")
        self.assertTrue(calls[0]["input"].startswith("The assistant's last message:\n\n"), calls[0])

        # The suggestion is saved with the conversation.
        self.kill_daemon(claude_environment)
        self.assertEqual(self.suggestion(claude_task["id"], claude_environment), generated, "The suggestion survives a daemon restart.")

    # case-contract: test_prompt_suggestion_disabled_dismiss_and_failures | `settings get` reports prompt suggestions on by default, and `settings set-prompt-suggestions off` turns them off: a Claude turn then launches without --prompt-suggestions, a Codex thread's instructions carry no suggestion rule, no fallback call runs and no suggestion is shown; turning them on again restores them. `conversation suggestion --dismiss` clears a suggestion, after which `--send` fails with no_suggestion; an unknown task is rejected. A fallback call that fails (on Claude an error result, on Codex a failed turn) leaves no suggestion and records a diagnostic, and an OpenCode task never gets a suggestion. In the visible UI the chip hugs a short suggestion, ending in its send arrow, wraps a long one onto two lines within the composer's column, and has no dismiss button, and a CLI dismiss removes the shown chip, and the Settings toggle turns suggestions off (no chip after the next turn) and back on (the chip returns after the next turn). Reopening an unanswered conversation recovers a missing suggestion as generated without a send. Recovery respects dismissal and the off switch.
    def test_prompt_suggestion_disabled_dismiss_and_failures(self):
        self.assertTrue(self.assert_success(self.call_cli("settings", "get")[0])["promptSuggestions"], "Suggestions are on by default.")
        self.assertFalse(self.assert_success(self.call_cli("settings", "set-prompt-suggestions", "off")[0])["promptSuggestions"])
        self.assertFalse(self.assert_success(self.call_cli("settings", "get")[0])["promptSuggestions"])
        self.assert_failure(self.call_cli("settings", "set-prompt-suggestions", "maybe", expected_status=2)[0], "invalid_argument")

        environment = self.install_claude_fixture("claude-fixture-suggestions-off")
        claude = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        task = self.create_task(title="Suggestions off", provider="claude")
        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "Tell me a very short dog story.",
                                          extra_environment=environment)[0])
        self.assertNotIn("--prompt-suggestions", self.claude_turns(environment)[0]["arguments"])
        codex_environment = self.install_codex_fixture("codex-fixture-suggestions-off-unique-turns-success")
        codex = codex_environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"]
        codex_task = self.create_task(title="Codex suggestions off", provider="codex")
        self.assert_success(self.call_cli("conversation", "send", codex_task["id"], "--message", "Summarize the workspace.",
                                          extra_environment=codex_environment)[0])
        saved = json.loads(Path(codex + ".history").read_text(encoding="utf-8"))
        self.assertNotIn("<next-prompt>", saved.get("threadStartDeveloperInstructions") or "", "No suggestion rule while off.")
        time.sleep(1.5)
        self.assertNotIn("thread/prediction/request", Path(codex + ".methods").read_text().splitlines())
        self.assertIsNone(self.suggestion(task["id"], environment))
        self.assertIsNone(self.suggestion(codex_task["id"], codex_environment))
        self.assertEqual((self.minimal_calls(claude), self.minimal_calls(codex)), ([], []), "No fallback call runs while off.")

        def recover():
            result = self.assert_success(self.call_cli("conversation", "suggestion", task["id"], "--recover",
                                                       extra_environment=environment)[0])
            return result["started"]

        self.assertFalse(recover(), "Disabled suggestions cannot recover.")
        # On again: the next turn gets one, which the user can dismiss.
        self.assertTrue(self.assert_success(self.call_cli("settings", "set-prompt-suggestions", "on")[0])["promptSuggestions"])
        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "Another short story.",
                                          extra_environment=environment)[0])
        self.assertEqual(self.wait_for_suggestion(task["id"], environment)["text"], self.NATIVE_SUGGESTION)
        dismissed = self.assert_success(self.call_cli("conversation", "suggestion", task["id"], "--dismiss", extra_environment=environment)[0])
        self.assertTrue(dismissed["dismissed"])
        self.assertFalse(recover(), "Recovery must respect dismissal.")
        self.assertIsNone(self.suggestion(task["id"], environment), "A dismissed suggestion is gone.")
        self.assert_failure(self.call_cli("conversation", "suggestion", task["id"], "--send", expected_status=1,
                                          extra_environment=environment)[0], "no_suggestion")
        unknown = str(uuid.uuid4())
        self.assert_failure(self.call_cli("conversation", "suggestion", unknown, expected_status=3)[0], "not_found")

        # A failing fallback call leaves nothing behind but a diagnostic.
        Path(claude + ".no-suggestion").touch()
        Path(claude + ".suggestion-fail").touch()
        self.assert_success(self.call_cli("conversation", "send", task["id"], "--message", "One more story.",
                                          extra_environment=environment)[0])
        self.wait_for(lambda: len(self.minimal_calls(claude)) == 1, "The fallback call should run.")
        self.wait_for(lambda: any(event.get("event") == "prompt_suggestion.fallback_failed" for event in self.diagnostic_events()),
                      "A failed fallback call is recorded.")
        self.assertIsNone(self.suggestion(task["id"], environment), "A failed fallback leaves no suggestion.")
        Path(claude + ".suggestion-fail").unlink()
        before = self.claude_turns(environment)
        self.assertTrue(recover())
        self.assertFalse(recover(), "An active or stored reply cannot be requested twice.")
        recovered = self.wait_for_suggestion(task["id"], environment)
        self.assertEqual((recovered["text"], recovered["source"]), (self.GENERATED_SUGGESTION, "generated"))
        self.assertEqual(self.claude_turns(environment), before)
        self.assertEqual(len(self.minimal_calls(claude)), 2)
        # Codex reports a failed call as a failed turn, which leaves nothing behind either.
        Path(codex + ".no-inline").touch()
        Path(codex + ".suggestion-fail").touch()
        self.assert_success(self.call_cli("conversation", "send", codex_task["id"], "--message", "Summarize it again.",
                                          extra_environment=codex_environment)[0])
        self.wait_for(lambda: len(self.minimal_calls(codex)) == 1, "The Codex fallback call should run.")
        self.wait_for(lambda: any(event.get("event") == "prompt_suggestion.fallback_failed" and event.get("provider") == "codex"
                                  for event in self.diagnostic_events()), "A failed Codex fallback call is recorded.")
        self.assertIsNone(self.suggestion(codex_task["id"], codex_environment), "A failed Codex fallback leaves no suggestion.")

        Path(codex + ".suggestion-fail").unlink()
        self.assertTrue(self.assert_success(self.call_cli("conversation", "suggestion", codex_task["id"], "--recover",
                                                         extra_environment=codex_environment)[0])["started"])
        self.assertEqual(self.wait_for_suggestion(codex_task["id"], codex_environment)["source"], "generated")
        # OpenCode routes to many models, so it gets no rule, no fallback and no suggestion.
        opencode = self.install_provider_fixture("opencode", "opencode-fixture-suggestions")
        opencode_environment = {"PLAYHOUSE_E2E_OPENCODE_EXECUTABLE": str(opencode)}
        opencode_task = self.create_task(title="OpenCode suggestions", provider="opencode")
        self.assert_success(self.call_cli("conversation", "send", opencode_task["id"], "--message", "Say hello.",
                                          extra_environment=opencode_environment)[0])
        time.sleep(1.5)
        self.assertIsNone(self.suggestion(opencode_task["id"], opencode_environment))
        self.assert_no_tag(opencode_task["id"], opencode_environment)
