from test_bridge_support import *
from test_bridge_support import __file__


SALAD_PROMPT = "Suggest a quick salad lunch."
SALAD_ANSWER = "A Greek salad takes ten minutes."
SOUP_PROMPT = "Suggest a quick soup supper."
SOUP_ANSWER = "Tomato soup takes twenty minutes."
DRESSING_PROMPT = "Add a dressing."
DRESSING_ANSWER = "Lemon and olive oil."
JUPITER_PROMPT = "Name the largest moon of Jupiter."
JUPITER_ANSWER = "Ganymede is the largest moon of Jupiter."
PASTA_PROMPT = "Suggest a quick pasta dinner."
PASTA_ANSWER = "Cacio e pepe takes fifteen minutes."
TACO_PROMPT = "Suggest a quick taco breakfast."
TACO_ANSWER = "Egg tacos take five minutes."


class BridgeTestCases30:
    def parallel_chat(self, name):
        self.assert_success(self.call_cli("settings", "set-default-provider", "claude")[0])
        self.assert_success(self.call_cli("settings", "clear-parent")[0])
        executable, environment = self.optimized_claude_fixture(name)
        chat_id = self.assert_success(self.call_cli("chat", "open", extra_environment=environment)[0])["id"]
        return executable, environment, chat_id

    def parallel_bubbles(self, environment):
        return self.assert_success(self.call_cli("chat", "bubble", "list", extra_environment=environment)[0])["bubbles"]

    def parallel_history(self, task_id, environment):
        return self.history_texts(task_id, environment)[0]

    def hold_parallel(self, executable, slug):
        Path(str(executable) + f".hold-parallel-{slug}").touch()

    def release_parallel(self, executable, slug):
        Path(str(executable) + f".parallel-{slug}-release").write_text("Release the parallel turn.\n", encoding="utf-8")

    # case-contract: test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder | The standalone chat can ask a question in parallel: the CLI's chat bubble send, and in the chat the Send in parallel button beside Send, put the message on a new page of its own that runs in a parallel bubble, its own conversation with a fresh provider session that opens like a New page turn, while the chat itself stays free: a message sent in the chat while the bubble answers runs and finishes there at once. chat bubble list reports the bubble with its question, whether it is still answering, and the chat's turn that was last when it was sent; in the app the bubble floats out of the chat sidebar's right edge, below the board header, showing its question and a spinner, and the chat shows a small placeholder with the question where the bubble's page will return. Once answered, the bubble shows it is done and opens into a larger view of its own conversation, where a follow-up continues the bubble's page in the same provider session. Closing it removes the bubble and its placeholder and inserts the bubble's page, all its turns together, into the chat at that spot, keeping the chat's order by time without splitting a page: right after the turn that was last when it was sent, unless the chat went on with that turn's page, in which case it returns above that page, and never at or after the chat's current page. So a bubble sent on the current page returns above it, a bubble whose page the chat went on with and then left for a new page returns above that earlier page, and a bubble sent at the end of a page the chat then left returns between the two. The returned page belongs to the chat, is listed among the chat's pages in that place, its messages are filed on it, the page labels show it there and jumping to its label shows its window. Bubbles, placement and the merge are Playhouse-owned, and the bubble's turns run through the standalone chat's provider-neutral New page path, so one representative provider (Claude) covers the case. The standalone chat wraps a long native Claude suggestion onto two lines with the send arrow and edit button inside the chip. Its parallel bubble omits --prompt-suggestions. Parallel send consumes recalled pages and includes their messages in the bubble only.
    def test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder(self):
        executable, environment, chat_id = self.parallel_chat("claude-fixture-parallel-bubbles")

        def send(message, *extra):
            self.assert_success(self.call_cli(
                "conversation", "send", chat_id, "--message", message, *extra, extra_environment=environment
            )[0])

        long_prompt = "Investigate why the new instances failed their health checks."
        from pathlib import Path
        Path(str(executable) + ".suggestion").write_text(long_prompt)
        send(JUPITER_PROMPT)
        suggestion = self.wait_for_suggestion(chat_id, environment)
        self.assertEqual((suggestion["source"], suggestion["text"]), ("native", long_prompt))
        status = self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])
        jupiter_page = status["activePage"]
        anchor_turn = self.assert_success(self.call_cli("conversation", "history", chat_id, extra_environment=environment)[0])["messages"][-1]["turnID"]

        # The bubble runs on its own while the chat keeps answering.
        self.hold_parallel(executable, "salad-lunch")
        command = ("chat", "bubble", "send", "--message", SALAD_PROMPT)
        process = self.start_cli(*command, extra_environment=environment)
        try:
            self.wait_for(lambda: Path(str(executable) + ".parallel-salad-lunch-active").exists(), "The parallel turn is held.", timeout=30)
            listed = self.parallel_bubbles(environment)
            self.assertEqual(len(listed), 1)
            salad = listed[0]
            self.assertEqual((salad["prompt"], salad["isRunning"], salad["anchorTurnID"], salad["chatID"]),
                             (SALAD_PROMPT, True, anchor_turn, chat_id))
            send(JUPITER_PROMPT)
            self.assertEqual(self.parallel_history(chat_id, environment),
                             [JUPITER_PROMPT, JUPITER_ANSWER, JUPITER_PROMPT, JUPITER_ANSWER],
                             "The chat answers while the bubble is still running, and shows none of the bubble's turns.")
            self.assertNotIn(SALAD_PROMPT, [page["title"] for page in self.chat_pages(environment)])
        finally:
            self.release_parallel(executable, "salad-lunch")
        sent = self.assert_success(self.finish_cli(process, command, timeout=60)[0])
        self.assertEqual(sent["bubble"]["id"], salad["id"])
        fresh = self.claude_turn_ending(executable, SALAD_PROMPT)
        jupiter_turn = self.claude_turn_ending(executable, JUPITER_PROMPT)
        self.assertNotIn("--prompt-suggestions", fresh["arguments"])
        self.assertFalse(fresh["resumed"], "The bubble starts a provider session of its own.")
        self.assertNotEqual(fresh["sessionID"], jupiter_turn["sessionID"])
        self.assertIn("The user started this new page for their message", fresh["userText"])
        self.assertNotIn(JUPITER_ANSWER, fresh["userText"], "None of the chat's turns travel with the bubble's question.")
        self.assertFalse(self.parallel_bubbles(environment)[0]["isRunning"])

        # A follow-up continues the bubble's page in its own session.
        self.assert_success(self.call_cli(
            "conversation", "send", salad["id"], "--message", DRESSING_PROMPT, extra_environment=environment
        )[0])
        follow_up = self.claude_turn_ending(executable, DRESSING_PROMPT)
        self.assertTrue(follow_up["resumed"])
        self.assertEqual(follow_up["sessionID"], fresh["sessionID"])
        self.assertEqual(self.parallel_history(salad["id"], environment), [SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER])

        # The chat kept adding to the anchor's page, so the bubble's page returns above it.
        closed = self.assert_success(self.call_cli("chat", "bubble", "close", salad["id"], extra_environment=environment)[0])
        self.assertIsNone(closed.get("afterTurnID"))
        self.assertEqual(self.parallel_bubbles(environment), [])
        self.assertEqual(self.parallel_history(chat_id, environment), [
            SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER,
            JUPITER_PROMPT, JUPITER_ANSWER, JUPITER_PROMPT, JUPITER_ANSWER,
        ])
        pages = self.chat_pages(environment)
        salad_page = next(page for page in pages if page["title"] == "Salad lunch")
        self.assertEqual(closed["pageIDs"], [salad_page["id"]])
        self.assertEqual(salad_page["chatID"], "default", "The returned page belongs to the chat.")
        self.assertIsNotNone(salad_page["closedAt"])
        self.assertEqual([page["id"] for page in pages], [jupiter_page["id"], salad_page["id"]],
                         "The returned page is listed before the page it returned above.")
        self.assertEqual(self.chat_page_texts(salad_page["id"], environment), [SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER])
        self.assertEqual(self.chat_page_texts(jupiter_page["id"], environment), [JUPITER_PROMPT, JUPITER_ANSWER, JUPITER_PROMPT, JUPITER_ANSWER])
        self.assertEqual(self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])["activePage"]["id"],
                         jupiter_page["id"], "The chat's current page stays current.")
        window = self.assert_success(self.call_cli(
            "conversation", "history", chat_id, "--page", salad_page["id"], "--limit", "4", extra_environment=environment
        )[0])
        self.assertEqual([message["text"] for message in window["messages"]], [SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER])

        def last_turn_id():
            messages = self.assert_success(self.call_cli("conversation", "history", chat_id, extra_environment=environment)[0])["messages"]
            return messages[-1]["turnID"]

        # A bubble whose page the chat goes on with, and then leaves, returns above that page;
        # a bubble sent at the end of a page the chat then leaves returns between the two pages.
        history = self.assert_success(self.call_cli("conversation", "history", chat_id, extra_environment=environment)[0])["messages"]
        salad_turn = next(message["turnID"] for message in history if message["text"] == DRESSING_ANSWER)
        soup = self.assert_success(self.call_cli("chat", "bubble", "send", "--message", SOUP_PROMPT, "--context-page", salad_page["id"], extra_environment=environment)[0])["bubble"]
        self.assertIn(SALAD_ANSWER, self.claude_turn_ending(executable, SOUP_PROMPT)["userText"])
        send(JUPITER_PROMPT)
        third_jupiter_turn = last_turn_id()
        taco = self.assert_success(self.call_cli("chat", "bubble", "send", "--message", TACO_PROMPT, extra_environment=environment)[0])["bubble"]
        self.assertEqual(taco["anchorTurnID"], third_jupiter_turn)
        send(PASTA_PROMPT, "--new-page")
        pasta_page = self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])["activePage"]
        self.assertEqual(pasta_page["title"], "Pasta dinner")
        jupiter_texts = [JUPITER_PROMPT, JUPITER_ANSWER] * 3
        closed_soup = self.assert_success(self.call_cli("chat", "bubble", "close", soup["id"], extra_environment=environment)[0])
        self.assertEqual(closed_soup["afterTurnID"], salad_turn, "The soup page returns above the page the chat went on with.")
        self.assertEqual(self.parallel_history(chat_id, environment), [
            SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER, SOUP_PROMPT, SOUP_ANSWER,
            *jupiter_texts, PASTA_PROMPT, PASTA_ANSWER,
        ])
        closed_taco = self.assert_success(self.call_cli("chat", "bubble", "close", taco["id"], extra_environment=environment)[0])
        self.assertEqual(closed_taco["afterTurnID"], third_jupiter_turn, "The taco page returns right after the page it was sent at the end of.")
        self.assertEqual(self.parallel_history(chat_id, environment), [
            SALAD_PROMPT, SALAD_ANSWER, DRESSING_PROMPT, DRESSING_ANSWER, SOUP_PROMPT, SOUP_ANSWER,
            *jupiter_texts, TACO_PROMPT, TACO_ANSWER, PASTA_PROMPT, PASTA_ANSWER,
        ])
        pages = self.chat_pages(environment)
        soup_page = next(page for page in pages if page["title"] == "Soup supper")
        taco_page = next(page for page in pages if page["title"] == "Taco breakfast")
        self.assertEqual([page["id"] for page in pages],
                         [pasta_page["id"], taco_page["id"], jupiter_page["id"], soup_page["id"], salad_page["id"]])
        self.assertEqual(self.chat_page_texts(jupiter_page["id"], environment), jupiter_texts, "No page is split.")
        self.assertEqual(self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])["activePage"]["id"], pasta_page["id"])

    # case-contract: test_parallel_chat_bubble_close_refused_while_generating | A parallel bubble cannot close while it is still answering: chat bubble close is invalid_transition, and in the app the bubble's close button is disabled while its spinner shows, so the bubble, its placeholder and its unfinished page stay where they are, and the chat lists no new page; once the answer arrives the same close succeeds. An unknown bubble is not_found, and a parallel send without a message is invalid_argument and opens no bubble. The close check reads Playhouse's own turn reservation, so one representative provider (Claude) covers the case.
    def test_parallel_chat_bubble_close_refused_while_generating(self):
        executable, environment, chat_id = self.parallel_chat("claude-fixture-parallel-refused")
        self.assert_failure(self.call_cli(
            "chat", "bubble", "send", "--message", "   ", expected_status=2, extra_environment=environment
        )[0], "invalid_argument")
        self.assertEqual(self.parallel_bubbles(environment), [])
        self.assert_failure(self.call_cli(
            "chat", "bubble", "close", str(uuid.uuid4()), expected_status=3, extra_environment=environment
        )[0], "not_found")

        self.hold_parallel(executable, "salad-lunch")
        command = ("chat", "bubble", "send", "--message", SALAD_PROMPT)
        process = self.start_cli(*command, extra_environment=environment)
        try:
            self.wait_for(lambda: Path(str(executable) + ".parallel-salad-lunch-active").exists(), "The parallel turn is held.", timeout=30)
            bubble = self.wait_for(lambda: next(iter(self.parallel_bubbles(environment)), None), "The bubble is listed.")
            self.assert_failure(self.call_cli(
                "chat", "bubble", "close", bubble["id"], expected_status=1, extra_environment=environment
            )[0], "invalid_transition")
            self.assertEqual([item["id"] for item in self.parallel_bubbles(environment)], [bubble["id"]])
            self.assertEqual(self.chat_pages(environment), [])
        finally:
            self.release_parallel(executable, "salad-lunch")
        self.assert_success(self.finish_cli(process, command, timeout=60)[0])
        closed = self.assert_success(self.call_cli("chat", "bubble", "close", bubble["id"], extra_environment=environment)[0])
        self.assertEqual(self.parallel_bubbles(environment), [])
        self.assertEqual([page["id"] for page in self.chat_pages(environment)], closed["pageIDs"])
        self.assertEqual(self.parallel_history(chat_id, environment), [SALAD_PROMPT, SALAD_ANSWER])

    # case-contract: test_parallel_chat_bubbles_persist_across_restart | Open parallel bubbles survive a restart: after the bridge daemon is killed while one bubble is still answering and another has answered (in the app, after a relaunch), chat bubble list still reports both with their questions and the chat turn each returns after, and the app shows both bubbles again with their placeholders. The new daemon follows the bubble turn that was running and files it on the bubble's own page, named by its close-turn, never on a page of the chat, which keeps its own messages. Both bubbles then close into place above the chat's current page, oldest first, with all their messages. The bubble is a standalone chat conversation of its own, so it recovers through the chat's provider-neutral restart path; one representative provider (Claude) covers the case.
    def test_parallel_chat_bubbles_persist_across_restart(self):
        executable, environment, chat_id = self.start_reattach_chat("claude-fixture-reattach-parallel")
        main_question = "Name a moon of Mars."
        self.send_filed_chat_turn(executable, environment, chat_id, main_question)
        main_page = self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])["activePage"]
        main_texts = [main_question, "Before restart.", "After restart."]

        # One bubble answers before the restart.
        ready = Path(str(executable) + ".reattach-ready")
        ready.unlink(missing_ok=True)
        hike_question = "Plan a weekend hike."
        command = ("chat", "bubble", "send", "--message", hike_question)
        sender = self.start_cli(*command, extra_environment=environment)
        self.wait_for(ready.is_file, "The first bubble's turn runs.")
        self.close_held_chat_turn(executable, "Weekend hike")
        Path(str(executable) + ".reattach-release-quiet").touch()
        hike = self.assert_success(self.finish_cli(sender, command, timeout=60)[0])["bubble"]
        self.wait_for(lambda: not self.claude_runs(environment), "The finished bubble turn's run is removed.")

        # The other is still answering when the daemon dies.
        ready.unlink(missing_ok=True)
        packing_question = "Write a packing list for the hike."
        sent = {}
        thread = threading.Thread(target=lambda: sent.setdefault("turn", self.call_cli(
            "chat", "bubble", "send", "--message", packing_question,
            expected_status=69, timeout=60, extra_environment=environment)), daemon=True)
        thread.start()
        self.wait_for(ready.is_file, "The second bubble's turn runs before the daemon dies.")
        agent = self.reattach_agent(environment)
        self.kill_daemon(environment)
        thread.join(timeout=20)
        self.assert_failure(sent["turn"][0], "service_unavailable")
        self.assertTrue(self.agent_process_alive(agent), "The agent outlives the daemon that started the bubble's turn.")

        bubbles = self.parallel_bubbles(environment)
        self.assertEqual([(bubble["prompt"], bubble["anchorTurnID"] is not None) for bubble in bubbles],
                         [(hike_question, True), (packing_question, True)])
        packing = bubbles[1]
        self.close_held_chat_turn(executable, "Packing list")
        Path(str(executable) + ".reattach-release-quiet").touch()
        self.wait_for(lambda: "After restart." in self.parallel_history(packing["id"], environment), "The followed bubble turn finishes.", timeout=40)
        self.wait_for(lambda: not self.parallel_bubbles(environment)[1]["isRunning"], "The followed bubble turn ends.", timeout=40)
        self.assertEqual([page["id"] for page in self.chat_pages(environment)], [main_page["id"]],
                         "The followed bubble turn is never filed on a page of the chat.")
        self.assertEqual(self.chat_page_texts(main_page["id"], environment), main_texts)

        self.assert_success(self.call_cli("chat", "bubble", "close", hike["id"], extra_environment=environment)[0])
        closed = self.assert_success(self.call_cli("chat", "bubble", "close", packing["id"], extra_environment=environment)[0])
        pages = self.chat_pages(environment)
        packing_page = next(page for page in pages if page["title"] == "Packing list")
        hike_page = next(page for page in pages if page["title"] == "Weekend hike")
        self.assertEqual(closed["pageIDs"], [packing_page["id"]])
        self.assertEqual(self.chat_page_texts(packing_page["id"], environment), [packing_question, "Before restart.", "After restart."])
        self.assertEqual([page["id"] for page in pages], [main_page["id"], packing_page["id"], hike_page["id"]])
        self.assertEqual(self.parallel_history(chat_id, environment), [
            hike_question, "Before restart.", "After restart.",
            packing_question, "Before restart.", "After restart.",
            *main_texts,
        ])
        self.assertEqual(self.parallel_bubbles(environment), [])

    def chat_boundaries(self, chat_id, environment):
        """The chat's messages as (provider, text), and each divider as (provider, text it follows)."""
        history = self.assert_success(self.call_cli("conversation", "history", chat_id, extra_environment=environment)[0])
        messages = {message["id"]: message["text"] for message in history["messages"]}
        return ([(message["provider"], message["text"]) for message in history["messages"]],
                [(item["provider"], messages[item["afterMessageID"]]) for item in history["providerBoundaries"]])

    def chat_provider(self, chat_id, environment, *change):
        return self.assert_success(self.call_cli("conversation", "provider", chat_id, *change, extra_environment=environment)[0])

    def hold_codex_turn(self, executable):
        for suffix in (".turn-active", ".turn-release"):
            Path(str(executable) + suffix).unlink(missing_ok=True)
        Path(str(executable) + ".hold-release").write_text("120", encoding="utf-8")

    def finish_codex_turn(self, executable, conversation_id, title, environment):
        """The held Codex turn names its page with the real close-turn, then ends."""
        self.assert_success(self.call_cli("chat", "page", "close-turn", conversation_id, "--continues", "false",
                                          "--new-title", title, extra_environment=environment)[0])
        Path(str(executable) + ".hold-release").unlink(missing_ok=True)
        Path(str(executable) + ".turn-release").write_text("Release the fixture turn.\n", encoding="utf-8")

    # case-contract: test_standalone_chat_changes_provider_and_model_while_answering | While the standalone chat answers, its provider and model can change: the provider menu and the model picker stay enabled, and the choice applies to parallel pages and to the chat's next turn while the running turn finishes on its own provider. With a Claude turn held, switching to Codex and picking GPT-6 Sol sends the next parallel page to Codex on that model while Claude still answers; with a Codex turn held, switching to Claude and picking Haiku sends the next parallel page to Claude on that model, and a follow-up queued during the Codex turn runs next on Claude with that model rather than with the running turn's. Each finished turn keeps its own provider's label, and the divider for the new provider shows after the turn that was running, never above it. A parallel page's own provider still can't change while it answers (invalid_transition). Closing the parallel page into the chat keeps the divider for the chosen provider. Claude and Codex are both covered because each runs and is switched away from through its own protocol.
    def test_standalone_chat_changes_provider_and_model_while_answering(self):
        claude, environment, chat_id = self.parallel_chat("claude-fixture-chat-provider-change")
        codex = self.install_provider_fixture("codex", "codex-fixture-chat-unique-turns-success")
        environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = str(codex)
        codex_active = Path(str(codex) + ".turn-active")

        def running():
            return self.assert_success(self.call_cli("conversation", "runtime", extra_environment=environment)[0])["activeTaskIDs"]

        def choose(provider, model):
            self.assertEqual(self.chat_provider(chat_id, environment, "set", provider)["conversationProvider"], provider)
            self.assert_success(self.call_cli("conversation", "model", chat_id, "set", model, extra_environment=environment)[0])

        # A Claude turn is held; the chat moves to Codex, and a parallel page runs there.
        self.hold_parallel(claude, "salad-lunch")
        claude_command = ("conversation", "send", chat_id, "--message", SALAD_PROMPT)
        claude_turn = self.start_cli(*claude_command, extra_environment=environment)
        codex_question = "What's a good side dish?"
        try:
            self.wait_for(Path(str(claude) + ".parallel-salad-lunch-active").exists, "The chat's Claude turn is held.", timeout=30)
            choose("codex", "gpt-6-sol")
            self.hold_codex_turn(codex)
            command = ("chat", "bubble", "send", "--message", codex_question)
            bubble_turn = self.start_cli(*command, extra_environment=environment)
            self.wait_for(codex_active.exists, "The parallel page runs on Codex.", timeout=30)
            bubble = self.parallel_bubbles(environment)[0]
            self.assertLessEqual({chat_id, bubble["id"]}, set(running()), "Claude still answers beside the Codex page.")
            self.assert_failure(self.call_cli("conversation", "provider", bubble["id"], "set", "claude",
                                              expected_status=1, extra_environment=environment)[0], "invalid_transition")
            self.finish_codex_turn(codex, bubble["id"], "Side dish", environment)
            self.assert_success(self.finish_cli(bubble_turn, command, timeout=60)[0])
            replies = [message for message in self.assert_success(self.call_cli(
                "conversation", "history", bubble["id"], extra_environment=environment)[0])["messages"] if message["role"] == "assistant"]
            self.assertTrue(replies)
            self.assertEqual({(reply["provider"], reply["modelID"]) for reply in replies}, {("codex", "gpt-6-sol")})
            self.assertIn(chat_id, running(), "The chat's Claude turn is still running.")
        finally:
            self.release_parallel(claude, "salad-lunch")
        self.assert_success(self.finish_cli(claude_turn, claude_command, timeout=60)[0])
        claude_messages = [("claude", SALAD_PROMPT), ("claude", SALAD_ANSWER)]
        self.assertEqual(self.chat_boundaries(chat_id, environment), (claude_messages, [("codex", SALAD_ANSWER)]),
                         "The turn stays Claude's, and the divider follows it.")
        page_messages = self.chat_boundaries(bubble["id"], environment)[0]
        self.assert_success(self.call_cli("chat", "bubble", "close", bubble["id"], extra_environment=environment)[0])
        earlier = [*page_messages, *claude_messages]
        page_end = ("claude", page_messages[-1][1])
        self.assertEqual(self.chat_boundaries(chat_id, environment), (earlier, [page_end, ("codex", SALAD_ANSWER)]),
                         "The returned page keeps the divider for the chosen provider.")
        self.assertEqual(self.chat_provider(chat_id, environment)["provider"], "codex")

        # A Codex turn is held; the chat moves back to Claude, and so do a parallel page and a queued message.
        codex_prompt = "Name a good bread."
        self.hold_codex_turn(codex)
        codex_command = ("conversation", "send", chat_id, "--message", codex_prompt, "--model", "gpt-6-luna")
        codex_turn = self.start_cli(*codex_command, extra_environment=environment)
        self.wait_for(codex_active.exists, "The chat's Codex turn is held.", timeout=30)
        choose("claude", "claude-haiku-4-6")
        self.assert_success(self.call_cli("chat", "bubble", "send", "--message", SOUP_PROMPT, extra_environment=environment)[0])
        self.assertIn(chat_id, running(), "The chat's Codex turn is still running.")
        self.assert_success(self.call_cli("conversation", "queue", chat_id, "--message", TACO_PROMPT, extra_environment=environment)[0])
        self.finish_codex_turn(codex, chat_id, "Bread", environment)
        self.assert_success(self.finish_cli(codex_turn, codex_command, timeout=90)[0])
        self.wait_for(lambda: TACO_ANSWER in self.parallel_history(chat_id, environment), "The queued message is answered.", timeout=40)
        for prompt in (SOUP_PROMPT, TACO_PROMPT):
            launched = self.claude_turn_ending(claude, prompt)["arguments"]
            self.assertEqual(launched[launched.index("--model") + 1], "claude-haiku-4-6")
        messages, boundaries = self.chat_boundaries(chat_id, environment)
        self.assertEqual(messages[:len(earlier) + 1], [*earlier, ("codex", codex_prompt)])
        answers = messages[len(earlier) + 1:-2]
        self.assertTrue(answers, "Codex answered its turn.")
        self.assertEqual({provider for provider, _ in answers}, {"codex"})
        self.assertEqual(messages[-2:], [("claude", TACO_PROMPT), ("claude", TACO_ANSWER)])
        self.assertEqual(boundaries, [page_end, ("codex", SALAD_ANSWER), ("claude", messages[-3][1])])

    # case-contract: test_standalone_chat_provider_change_survives_restart_mid_turn | A standalone chat turn whose provider changed while it ran survives a daemon restart: the next daemon reattaches the turn to the provider that started it, files its answers once under that provider on the chat's page, and keeps the newly chosen provider for the chat, with its divider after the finished turn. A model chosen mid-turn for the running provider also stays after the restart instead of returning to the turn's own. This holds for a Claude turn switched to Codex and for a Codex turn switched to Claude, which reattach through different provider records. A message sent while the turn runs steers it on the provider that started it, whatever provider is chosen, and stopping that turn keeps the choice, with the divider after the stopped turn; both are covered for Claude and Codex, whose steering and interrupts differ. OpenCode shares the switch, and its own steer, stop and restart cases cover its protocol.
    def test_standalone_chat_provider_change_survives_restart_mid_turn(self):
        claude, environment, chat_id = self.start_reattach_chat("claude-fixture-reattach-provider-change")
        codex = self.install_provider_fixture("codex", "codex-fixture-reattach-provider-change")
        environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = str(codex)
        expected = []
        sent_models = {"claude": "claude-sonnet-4-6", "codex": "gpt-6-luna"}
        chosen_models = {"claude": "claude-haiku-4-6", "codex": "gpt-6-sol"}

        def model():
            return self.assert_success(self.call_cli("conversation", "model", chat_id, extra_environment=environment)[0])["modelID"]

        for provider, executable, other, question in (
            ("claude", claude, "codex", "Name a moon of Mars."),
            ("codex", codex, "claude", "Name a moon of Saturn."),
        ):
            ready = Path(str(executable) + ".reattach-ready")
            sent = {}
            sender = threading.Thread(target=lambda: sent.setdefault("turn", self.call_cli(
                "conversation", "send", chat_id, "--message", question, "--model", sent_models[provider],
                expected_status=69, timeout=60, extra_environment=environment)), daemon=True)
            sender.start()
            self.wait_for(ready.is_file, f"The {provider} turn runs.")
            self.assert_success(self.call_cli("conversation", "model", chat_id, "set", chosen_models[provider], extra_environment=environment)[0])
            self.chat_provider(chat_id, environment, "set", other)
            self.kill_daemon(environment)
            sender.join(timeout=20)
            self.assert_failure(sent["turn"][0], "service_unavailable")
            if arguments.electron:
                self.start_electron_core(environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"])
            self.close_held_chat_turn(executable)
            Path(str(executable) + ".reattach-release-quiet").touch()
            expected += [(provider, text) for text in (question, "Before restart.", "After restart.")]
            self.wait_for(lambda: self.chat_boundaries(chat_id, environment)[0] == expected,
                          f"The next daemon finishes the turn on {provider}.", timeout=40)
            self.wait_for(lambda: self.chat_boundaries(chat_id, environment)[1][-1:] == [(other, "After restart.")],
                          "The divider for the chosen provider follows the finished turn.")
            self.assertEqual(self.chat_provider(chat_id, environment)["provider"], other, "The chosen provider stays.")
        page = self.assert_success(self.call_cli("chat", "status", extra_environment=environment)[0])["activePage"]
        self.assertEqual(self.chat_page_texts(page["id"], environment), [text for _, text in expected], "Each turn is filed once.")

        # A message sent mid-turn steers the running provider, and a stop keeps the chosen one.
        for provider, executable, other in (("claude", claude, "codex"), ("codex", codex, "claude")):
            self.assertEqual(model(), chosen_models[provider], "The model chosen before the restart stays.")
            ready = Path(str(executable) + ".reattach-ready")
            ready.unlink(missing_ok=True)
            question, steer = f"Name a {provider} color.", f"Make the {provider} color warm."
            sending = self.start_background_cli("conversation", "send", chat_id, "--message", question, expected_status=1, environment=environment)
            self.wait_for(ready.is_file, f"The {provider} turn runs.")
            self.chat_provider(chat_id, environment, "set", other)
            self.assertTrue(self.assert_success(self.call_cli("conversation", "steer", chat_id, "--message", steer, extra_environment=environment)[0])["accepted"])
            self.wait_for(lambda: steer in json.dumps(self.jsonl(str(executable) + ".reattach-steers")), f"{provider} receives the steer.")
            self.assertTrue(self.assert_success(self.call_cli("conversation", "stop", chat_id, extra_environment=environment)[0])["interrupted"])
            self.finish_background_cli(sending)
            messages, boundaries = self.chat_boundaries(chat_id, environment)
            stopped = messages[messages.index((provider, question)):]
            self.assertIn((provider, steer), stopped)
            self.assertEqual({item for item, _ in stopped}, {provider})
            self.assertEqual(boundaries[-1], (other, stopped[-1][1]), "The divider follows the stopped turn.")
            self.assertEqual(self.chat_provider(chat_id, environment)["provider"], other)

    # case-contract: test_standalone_chat_question_after_provider_change_stays_with_its_provider | A question a standalone chat turn asks after the chat's provider changed is answered by the provider that asked it, even when that provider's process has ended: the saved question survives, its answer starts a turn on the provider that asked with one of that provider's models, and the chat keeps the newly chosen provider, which runs a follow-up queued behind the answer. Claude and Codex are both covered because each raises its question and ends through its own protocol.
    def test_standalone_chat_question_after_provider_change_stays_with_its_provider(self):
        claude, environment, chat_id = self.start_reattach_chat("claude-fixture-reattach-provider-question")
        codex = self.install_provider_fixture("codex", "codex-fixture-reattach-provider-question")
        environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = str(codex)
        for provider, executable, other, ask, end in (
            ("claude", claude, "codex", ".reattach-ask", ".reattach-exit"),
            ("codex", codex, "claude", ".reattach-raise", ".reattach-die"),
        ):
            ready = Path(str(executable) + ".reattach-ready")
            ready.unlink(missing_ok=True)
            sending = self.start_background_cli("conversation", "send", chat_id, "--message", f"Paint it with {provider}.",
                                                expected_status=1, environment=environment)
            self.wait_for(ready.is_file, f"The {provider} turn runs.")
            self.chat_provider(chat_id, environment, "set", other)
            Path(str(executable) + ask).touch()

            def question():
                return self.assert_success(self.call_cli("conversation", "history", chat_id, extra_environment=environment)[0]).get("pendingUserInputRequest")

            request = self.wait_for(question, f"{provider} asks its question.")
            Path(str(executable) + end).touch()
            self.finish_background_cli(sending)
            self.assertEqual(question()["id"], request["id"], "The question outlives its process.")
            ready.unlink()
            command = ("conversation", "answer-user-input", chat_id, request["id"], "--answer", f"{request['questions'][0]['id']}=red")
            answering = self.start_cli(*command, extra_environment=environment)
            self.wait_for(ready.is_file, f"The answer reaches {provider}.")
            self.assertIn("Answer: red", self.reattach_prompt_text(ready))
            follow_up = f"Then varnish it after {provider}."
            other_executable = codex if other == "codex" else claude
            other_ready = Path(str(other_executable) + ".reattach-ready")
            other_ready.unlink(missing_ok=True)
            self.assert_success(self.call_cli("conversation", "queue", chat_id, "--message", follow_up, extra_environment=environment)[0])
            self.close_held_chat_turn(executable)
            Path(str(executable) + ".reattach-release-quiet").touch()
            self.wait_for(other_ready.is_file, f"The follow-up queued behind the answer runs on {other}.")
            self.assertIn(follow_up, self.reattach_prompt_text(other_ready))
            self.close_held_chat_turn(other_executable)
            Path(str(other_executable) + ".reattach-release-quiet").touch()
            self.assertTrue(self.assert_success(self.finish_cli(answering, command, timeout=60)[0])["accepted"])
            messages, boundaries = self.chat_boundaries(chat_id, environment)
            replies = [message["modelID"] for message in self.assert_success(self.call_cli(
                "conversation", "history", chat_id, extra_environment=environment)[0])["messages"]
                if message["role"] == "assistant" and message["provider"] == provider]
            self.assertEqual({item.startswith("gpt-") for item in replies}, {provider == "codex"}, replies)
            self.assertEqual(messages[-4:], [(provider, "After restart."), (other, follow_up), (other, "Before restart."), (other, "After restart.")])
            self.assertEqual(boundaries[-1], (other, "After restart."))
            self.assertEqual(self.chat_provider(chat_id, environment)["provider"], other)

    # case-contract: test_claude_goal_runs_native_goal_command | A Claude task runs goals through Claude Code's own /goal command: Claude reports goal support and its composer shows the Goal button. Without a session a Claude task has no goal, a blank objective is rejected, and pausing or resuming with no such goal is rejected, none of them reaching Claude. Setting a goal, from the CLI or by submitting goal entry in the composer, sends exactly /goal followed by the objective as the turn's whole prompt and returns when that turn ends; the task title is generated from the objective without the command, and the transcript shows the command and the turn's answer. The goal is read back from Claude Code's session transcript: once a check finds it met it reads as complete, with the check's duration and tokens, across fresh reads, and the window shows a Goal achieved row after the completing turn. While a held goal turn runs the goal reads as active and the window shows it as a pursued goal that is working; pausing stops that turn and clears the goal in the session with /goal clear, keeping the objective as a paused goal across fresh reads, and pausing again is rejected; resuming sends only the objective's /goal command again, leaving an unsent comment pending in the composer, and the goal completes. Clearing an active goal stops its turn and sends /goal clear, clearing a paused goal sends nothing, and either way the goal then reads as none and the window hides it. While the /goal clear that finishes a pause or a clear of an active goal runs, the session lists no running turn and the window offers neither Stop nor Continue. A message sent while that /goal clear runs waits for it and then runs as the next turn. A goal set in a fresh session, such as an optimized-context follow-up's, carries the turn's handoff context in the instructions Claude launches with, never ahead of the command. Clearing a met goal also makes it read as none, and an objective over 4,000 characters is rejected. While a goal is active, Stop leaves it set and an optimized-context follow-up keeps the goal's session instead of starting a fresh one. A goal whose resumed session Claude Code no longer has starts a new session with the recovered conversation in its launch instructions and the bare command as its prompt. The fresh optimized goal sends the bare command even when the task has a todo.
    def test_claude_goal_runs_native_goal_command(self):
        environment = self.install_claude_fixture("claude-fixture-goal")
        environment["CLAUDE_CONFIG_DIR"] = str(self.data_directory / "claude-config")
        executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        fixture_history = Path(executable + ".history")
        hold = Path(executable + ".goal-hold")
        working = Path(executable + ".goal-working")
        clear_hold = Path(executable + ".goal-clear-hold")
        clearing = Path(executable + ".goal-clearing")

        def fixture_turns():
            return json.loads(fixture_history.read_text(encoding="utf-8"))["turns"] if fixture_history.exists() else []

        def goal_commands():
            return [turn["goalCommand"] for turn in fixture_turns() if "goalCommand" in turn]

        def goal(task_id, *arguments, expected_status=0):
            response = self.call_cli("conversation", "goal", task_id, *arguments,
                                     extra_environment=environment, expected_status=expected_status)[0]
            return self.assert_success(response) if expected_status == 0 else response

        def start_held_goal(task_id, objective):
            working.unlink(missing_ok=True)
            hold.touch()
            command = ("conversation", "goal", task_id, "set", "--text", objective)
            process = self.start_cli(*command, extra_environment=environment)
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and not working.exists():
                time.sleep(0.02)
            self.assertTrue(working.exists(), f"The goal turn for {objective!r} should be working.")
            return process, command

        task = self.create_task("Untitled task", provider="claude")
        task_id = task["id"]
        self.assertEqual(
            self.assert_success(self.call_cli("conversation", "provider", task_id, extra_environment=environment)[0]),
            {"provider": "claude", "supportsGoals": True}, "Claude tasks support goals.",
        )
        self.assertIsNone(goal(task_id, "get"), "A Claude task with no session has no goal.")
        self.assert_failure(goal(task_id, "set", "--text", "   ", expected_status=2), "invalid_argument")
        self.assertIn("no paused goal", goal(task_id, "resume", expected_status=1)["error"]["message"])
        self.assertIn("no active goal", goal(task_id, "pause", expected_status=1)["error"]["message"])
        self.assertEqual(goal_commands(), [], "Rejected goal changes reach no Claude turn.")

        # Setting a goal runs Claude Code's own /goal command as the turn and returns when it ends.
        objective = "Write done.txt containing ok"
        met = goal(task_id, "set", "--text", objective)
        session_id = self.assert_success(self.call_cli("task", "get", task_id)[0])["claudeSessionID"]
        self.assertEqual(
            {key: met.get(key) for key in ("threadId", "objective", "status", "tokensUsed", "timeUsedSeconds")},
            {"threadId": session_id, "objective": objective, "status": "complete", "tokensUsed": 1234, "timeUsedSeconds": 4},
            "The met goal carries the check's duration and tokens.",
        )
        goal_turn = next(turn for turn in fixture_turns() if turn.get("goalCommand") == objective)
        self.assertEqual(goal_turn["userText"], f"/goal {objective}", "The prompt is exactly the /goal command.")
        # The title is generated in the background once the goal is set, so it may land after the goal returns.
        title_turns = []
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            title_turns = [turn for turn in fixture_turns() if turn.get("userText", "").startswith("Write a concise task title")]
            if title_turns and self.assert_success(self.call_cli("task", "get", task_id)[0])["title"] == "Generated Claude title":
                break
            time.sleep(0.1)
        self.assertTrue(title_turns and objective in title_turns[-1]["userText"], "The title is generated from the objective.")
        self.assertNotIn("/goal", title_turns[-1]["userText"], "The title request leaves out the command.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", task_id)[0])["title"], "Generated Claude title")
        messages = self.assert_success(self.call_cli("conversation", "history", task_id)[0])["messages"]
        self.assertEqual(len(messages), len({message["id"] for message in messages}), "Each saved goal message appears once.")
        self.assertIn(f"/goal {objective}", [message["text"] for message in messages if message["role"] == "user"])
        self.assertIn(f"The goal is met: {objective}", [message["text"] for message in messages if message["role"] == "assistant"])
        self.assertEqual(goal(task_id, "get"), met, "The met goal reads as complete across fresh reads.")

        # Pausing stops the running goal turn and clears the goal in the session.
        second = "Keep the build green"
        process, command = start_held_goal(task_id, second)
        try:
            active = goal(task_id, "get")
            self.assertEqual((active["objective"], active["status"]), (second, "active"))
            paused = goal(task_id, "pause")
            self.assertEqual((paused["objective"], paused["status"]), (second, "paused"))
        finally:
            hold.unlink(missing_ok=True)
        self.assert_success(self.finish_cli(process, command)[0])
        self.assertEqual(goal_commands()[-2:], [second, "clear"], "Pausing sends /goal clear after the stopped goal turn.")
        self.assertTrue(next(turn for turn in fixture_turns() if turn.get("goalCommand") == second)["interrupted"])
        self.assertEqual(goal(task_id, "get")["status"], "paused", "The paused goal persists across fresh reads.")
        self.assertIn("no active goal", goal(task_id, "pause", expected_status=1)["error"]["message"])

        # Resuming sends the objective's /goal command again.
        resumed = goal(task_id, "resume")
        self.assertEqual((resumed["objective"], resumed["status"]), (second, "complete"))
        self.assertEqual(goal_commands()[-1], second)
        self.assertEqual(goal(task_id, "get")["status"], "complete")

        # Clearing an active goal stops its turn and clears it in the session.
        third = "Document the release"
        process, command = start_held_goal(task_id, third)
        session = goal(task_id, "get")["threadId"]
        clearing.unlink(missing_ok=True)
        clear_hold.touch()
        clear_command = ("conversation", "goal", task_id, "clear")
        clear_process = self.start_cli(*clear_command, extra_environment=environment)
        try:
            self.wait_for(clearing.exists, timeout=20, message="Clearing stops the goal turn and starts /goal clear.")
            runtime = self.assert_success(self.call_cli("conversation", "runtime", extra_environment=environment)[0])
            self.assertNotIn(session, runtime["activeThreadIDs"], "The /goal clear that finishes a clear is no running turn.")
            # A message sent meanwhile waits for the /goal clear instead of failing.
            note = "Note the release date."
            send_command = ("conversation", "send", task_id, "--message", note)
            send_process = self.start_cli(*send_command, extra_environment=environment)
            self.wait_for(lambda: self.assert_success(self.call_cli("task", "get", task_id)[0]).get("pendingSubmittedPrompt") == note,
                          "The message sent during /goal clear is accepted.")
        finally:
            clear_hold.unlink(missing_ok=True)
            hold.unlink(missing_ok=True)
        self.assertIsNone(self.assert_success(self.finish_cli(clear_process, clear_command)[0]))
        self.assert_success(self.finish_cli(process, command)[0])
        self.assert_success(self.finish_cli(send_process, send_command)[0])
        turns = fixture_turns()
        clear_index = max(index for index, turn in enumerate(turns) if turn.get("goalCommand") == "clear")
        self.assertIn(note, [turn.get("userText") for turn in turns[clear_index + 1:]], "The message runs after /goal clear.")
        self.assertEqual(goal_commands()[-2:], [third, "clear"])
        self.assertIsNone(goal(task_id, "get"), "A cleared goal reads as none.")

        # Clearing a paused goal needs nothing from Claude Code.
        fourth = "Tidy the changelog"
        process, command = start_held_goal(task_id, fourth)
        try:
            self.assertEqual(goal(task_id, "pause")["status"], "paused")
        finally:
            hold.unlink(missing_ok=True)
        self.assert_success(self.finish_cli(process, command)[0])
        sent = len(goal_commands())
        self.assertIsNone(goal(task_id, "clear"))
        self.assertEqual(len(goal_commands()), sent, "Clearing a paused goal sends no command.")
        self.assertIsNone(goal(task_id, "get"))

        # A goal set in a fresh session carries the turn's context in its launch instructions,
        # since Claude Code runs /goal only from the very start of the prompt.
        seeded = self.create_task("Seeded goal task", provider="claude")
        self.assert_success(self.call_cli("conversation", "context-mode", seeded["id"], "set", "optimized")[0])
        self.assert_success(self.call_cli("conversation", "send", seeded["id"], "--message", "Survey the repository.",
                                          extra_environment=environment)[0])
        survey_session = self.assert_success(self.call_cli("task", "get", seeded["id"])[0])["claudeSessionID"]
        self.assert_success(self.call_cli("task", "todo", "add", seeded["id"], "--title", "Review survey")[0])
        seeded_goal = goal(seeded["id"], "set", "--text", "Summarize the survey")
        self.assertEqual(seeded_goal["status"], "complete")
        self.assertNotEqual(seeded_goal["threadId"], survey_session, "The optimized follow-up starts a fresh session.")
        seeded_turn = next(turn for turn in fixture_turns() if turn.get("goalCommand") == "Summarize the survey")
        self.assertEqual(seeded_turn["userText"], "/goal Summarize the survey", "No context goes ahead of the command.")
        instructions = seeded_turn["arguments"][seeded_turn["arguments"].index("--append-system-prompt") + 1]
        self.assertIn("<playhouse-handoff-context>", instructions)
        self.assertIn("Survey the repository.", instructions, "The seed reaches Claude in its launch instructions.")

        # Clearing a met goal makes it read as none, and an over-long goal is rejected.
        self.assertIsNone(goal(seeded["id"], "clear"))
        self.assertIsNone(goal(seeded["id"], "get"), "A cleared met goal reads as none.")
        self.assert_failure(goal(seeded["id"], "set", "--text", "x" * 4001, expected_status=2), "invalid_argument")

        # While a goal is active, an optimized follow-up keeps the goal's session.
        process, command = start_held_goal(seeded["id"], "Hold the survey goal")
        try:
            held_session = self.assert_success(self.call_cli("task", "get", seeded["id"])[0])["claudeSessionID"]
            self.assert_success(self.call_cli("conversation", "stop", seeded["id"], extra_environment=environment)[0])
        finally:
            hold.unlink(missing_ok=True)
        stopped = self.assert_success(self.finish_cli(process, command)[0])
        self.assertEqual((stopped["objective"], stopped["status"]), ("Hold the survey goal", "active"), "Stop leaves the goal set.")
        self.assert_success(self.call_cli("conversation", "send", seeded["id"], "--message", "Status update?",
                                          extra_environment=environment)[0])
        follow_up = [turn for turn in fixture_turns() if turn.get("userText", "").endswith("Status update?")][-1]
        self.assertEqual((follow_up["sessionID"], follow_up["resumed"]), (held_session, True), "The goal's session is kept.")
        self.assertEqual(self.assert_success(self.call_cli("task", "get", seeded["id"])[0])["claudeSessionID"], held_session)
        self.assertIsNone(goal(seeded["id"], "clear"))

        # A goal whose resumed session is missing gets the recovered conversation in its launch instructions.
        self.assert_success(self.call_cli("conversation", "context-mode", seeded["id"], "set", "full")[0])
        Path(executable + ".missing-resume").write_text("Playhouse test owns this missing-session trigger.\n", encoding="utf-8")
        self.assertEqual(goal(seeded["id"], "set", "--text", "Recheck the survey")["status"], "complete")
        recovered = next(turn for turn in fixture_turns() if turn.get("goalCommand") == "Recheck the survey")
        self.assertEqual(recovered["userText"], "/goal Recheck the survey", "No recovered context goes ahead of the command.")
        recovered_instructions = recovered["arguments"][recovered["arguments"].index("--append-system-prompt") + 1]
        self.assertIn("Survey the repository.", recovered_instructions, "The recovered conversation reaches Claude in its launch instructions.")
