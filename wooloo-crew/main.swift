import Darwin
import Foundation

/// `wooloo-crew`: what a Crew role runs to find a peer and send it a message. It is installed by
/// digest under Application Support, so it must not need anything from the app's bundle.
func run() -> Int32 {
    // A core that stops reading must be an error, not the end of the process.
    signal(SIGPIPE, SIG_IGN)
    let environment = ProcessInfo.processInfo.environment
    let messaging = CrewMessaging(
        environment: environment,
        readInput: { limit in
            var data = Data()
            while data.count < limit,
                  let chunk = try FileHandle.standardInput.read(upToCount: limit - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
            return data
        },
        git: CrewRoot.processGit,
        connect: { hc, session in
            try ProcessCoreTransport(executable: hc, arguments: ["connect", "--session", session],
                                     environment: CrewMessaging.coreEnvironment(environment))
        })
    let output = messaging.run(Array(CommandLine.arguments.dropFirst()))
    if let text = output.standardOutput { print(text) }
    if let text = output.standardError { FileHandle.standardError.write(Data((text + "\n").utf8)) }
    return output.status
}

exit(run())
