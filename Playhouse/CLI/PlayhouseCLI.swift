import Foundation
#if canImport(PlayhouseCore)
import PlayhouseCore
#endif

@main
enum PlayhouseCLI {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let requestID = UUID().uuidString
        let command = CLICommandCatalog.command(matching: arguments)
        let requestsHelp = arguments.isEmpty || arguments.first == "help"
            || ["--help", "-h"].contains(arguments.first { $0.hasPrefix("-") } ?? "")
        let name = requestsHelp ? "help" : command.map { arguments.prefix($0.words.count).joined(separator: ".") }
            ?? (arguments == SideChatReadOnlyPolicy.hookSubcommand ? "hook.side-chat-pre-tool-use" : "invalid")
        let knownFlags = Set(command?.arguments.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" })
            .filter { $0.hasPrefix("--") }.map(String.init) ?? [])
        var fields = [
            "command": name,
            "requestID": requestID,
            "argumentCount": String(arguments.count),
            "argumentNames": Set(arguments).intersection(knownFlags).sorted().joined(separator: ",")
        ]
        if let command, command.arguments.hasPrefix("<task-id>"),
           let target = arguments.dropFirst(command.words.count).first.flatMap(UUID.init(uuidString:)) {
            fields["taskID"] = target.uuidString
        }
        let started = DispatchTime.now().uptimeNanoseconds
        PlayhouseDiagnostics.record("cli.command.started", fields: fields)
        let status = run(arguments, requestID: requestID)
        fields["durationMilliseconds"] = PlayhouseDiagnostics.elapsedMilliseconds(since: started)
        fields["exitStatus"] = String(status)
        PlayhouseDiagnostics.recordAndFlush(status == 0 ? "cli.command.succeeded" : "cli.command.failed", fields: fields)
        if status != 0 { exit(status) }
    }

    private static func run(_ arguments: [String], requestID: String) -> Int32 {
        do {
            if let help = try helpRequest(arguments) {
                let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
                print(CLICommandCatalog.helpText(selecting: help.words, for: help.audience, executable: executable))
                return 0
            }
        } catch {
            printResponse(.failure(BridgeRequest(command: "help"), code: "invalid_argument", message: error.localizedDescription))
            return 2
        }

        // Claude Code's read-only side chat hook: answered here, without the daemon, for each tool call.
        if arguments == SideChatReadOnlyPolicy.hookSubcommand {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let cliPaths = [CommandLine.arguments[0]] + (Bundle.main.executableURL.map { [$0.path] } ?? [])
            if let output = SideChatReadOnlyPolicy.hookOutput(for: input, cliPaths: cliPaths) {
                FileHandle.standardOutput.write(output)
            }
            return 0
        }

        do {
            if let local = try runLocally(arguments, requestID: requestID) {
                printResponse(local)
                if !local.ok { return exitStatus(for: local.error?.code) }
                return 0
            }
        } catch {
            let invalid = BridgeRequest(command: "invalid")
            printResponse(.failure(invalid, code: "invalid_argument", message: error.localizedDescription))
            return 2
        }

        var request: BridgeRequest
        do {
            request = try parse(arguments)
        } catch {
            let invalid = BridgeRequest(command: "invalid")
            printResponse(.failure(invalid, code: "invalid_argument", message: error.localizedDescription))
            return 2
        }

        request.id = requestID
        let configuredRequest = request.configuredForCaller()

        do {
            let response = try BridgeClient().send(configuredRequest) { event in
                printJSON(event)
            }
            printResponse(response)
            guard response.ok else { return exitStatus(for: response.error?.code) }
            // A plugin that renders with errors still answers with the full report, but fails the process.
            if ["plugin.render", "plugin.service"].contains(configuredRequest.command),
               case .array(let errors)? = response.result?.object?["errors"], !errors.isEmpty {
                return 1
            }
            return 0
        } catch {
            let unavailable = BridgeResponse.failure(
                configuredRequest,
                code: "service_unavailable",
                message: error.localizedDescription
            )
            printResponse(unavailable)
            return 69
        }
    }



}
