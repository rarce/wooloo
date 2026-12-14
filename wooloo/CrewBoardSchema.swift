import Foundation

/// `.herdr/status.schema.json` and the board `up` seeds, as herdr-crew's `board::schema`
/// writes them, byte for byte: the instructions for whoever writes the board.
enum CrewBoardSchema {
    /// What the schema depends on.
    struct Input: Equatable, Sendable {
        var roles: [String]
        /// The roles that allow extra instances.
        var extras: [String]
        var writer: String
        /// The board file as the manifest names it (`.herdr/status.json`).
        var file: String
        var isTree: Bool
    }

    /// `generate`: the content of `status.schema.json`.
    static func generate(_ input: Input) -> String {
        let roles = input.roles.joined(separator: ", ")
        let extras = input.extras.joined(separator: ", ")
        let writer = input.writer, file = input.file

        let sessionsText: String
        let sessionsDescription: String
        let roleSchema: CrewJSON
        let orderText = "One entry per session, each name at most once. The board orders them as roles[] in .herdr/crew.toml, each extra instance after its role by number."
        if input.isTree {
            sessionsText = "Status board of the crew coordinator (\(roles)) and any native subagent workers it delegates to."
            sessionsDescription = "One entry for the coordinator plus any tracked native subagent workers, each name at most once. The board orders the coordinator first, followed by workers in listed order."
            roleSchema = object([
                ("description", .string("Session name: the coordinator role (\(roles)) or a valid worker name ([a-z][a-z0-9_-]{0,31}, e.g. dev, reviewer).")),
                ("anyOf", .array([
                    object([("enum", strings(input.roles))]),
                    object([
                        ("type", .string("string")), ("minLength", integer(1)), ("maxLength", integer(32)),
                        ("pattern", .string("^[a-z][a-z0-9_-]{0,31}$")),
                    ]),
                ])),
            ])
        } else if input.extras.isEmpty {
            sessionsText = "Status board of the crew sessions, one per role (\(roles))."
            sessionsDescription = orderText
            roleSchema = object([("description", .string("The session's role.")), ("enum", strings(input.roles))])
        } else {
            sessionsText = "Status board of the crew sessions, one per role (\(roles)), plus the extra instances <role>-N of \(extras) that \(writer) starts with `herdr-crew add <role>` once the user agrees."
            sessionsDescription = orderText
            roleSchema = object([
                ("description", .string("Session name: a role (\(roles)) or an extra instance <role>-N (N >= 2) of \(extras).")),
                ("anyOf", .array([
                    object([("enum", strings(input.roles))]),
                    object([
                        ("type", .string("string")),
                        ("pattern", .string("^(\(input.extras.joined(separator: "|")))-([2-9]|[1-9][0-9]+)$")),
                    ]),
                ])),
            ])
        }

        func stringList(_ description: String) -> CrewJSON {
            object([
                ("description", .string(description)), ("type", .string("array")),
                ("items", object([("type", .string("string")), ("minLength", integer(1))])),
            ])
        }
        let dateTime = [("type", CrewJSON.string("string")), ("format", .string("date-time"))]

        let schema = object([
            ("$schema", .string("https://json-schema.org/draft/2020-12/schema")),
            ("$id", .string("status.schema.json")),
            ("title", .string("Status of the herdr sessions")),
            ("description", .string("\(sessionsText) It lives in \(file) (not versioned) and `herdr-crew board` draws it. ONLY \(writer) writes it, on every state change of any session; the others report to \(writer) and never edit this file. Atomic writes: write the whole JSON to \(file).tmp and rename it to \(file) (mv), never edit in place. Short texts, one line each.")),
            ("type", .string("object")),
            ("additionalProperties", .bool(false)),
            ("required", strings(["version", "updatedAt", "updatedBy", "sessions", "owner"])),
            ("properties", object([
                ("$schema", object([
                    ("description", .string("Relative path to this schema so that editors validate the file; from .herdr/status.json it is \"status.schema.json\".")),
                    ("type", .string("string")),
                ])),
                ("version", object([("description", .string("Format version. Always 1 today.")), ("const", integer(1))])),
                ("updatedAt", object([
                    ("description", .string("Time of the last write, ISO 8601 with an offset (e.g. 2026-09-25T09:10:00-03:00). Updated on every write.")),
                ] + dateTime)),
                ("updatedBy", object([("description", .string("Who wrote the file. Only \(writer).")), ("const", .string(writer))])),
                ("sessions", object([
                    ("description", .string(sessionsDescription)), ("type", .string("array")),
                    ("items", object([("$ref", .string("#/$defs/session"))])),
                ])),
                ("owner", object([
                    ("description", .string("What the sessions are waiting for from the user (the \"Waiting on you\" section). Empty lists when there is nothing.")),
                    ("type", .string("object")),
                    ("additionalProperties", .bool(false)),
                    ("required", strings(["urgent", "beforeMain", "optional"])),
                    ("properties", object([
                        ("urgent", stringList("What blocks work right now and needs the user.")),
                        ("beforeMain", stringList("What the user must do before the next merge into main.")),
                        ("optional", stringList("What the user can do whenever; it blocks nothing.")),
                    ])),
                ])),
                ("recent", object([
                    ("description", .string("Optional: latest relevant events, newest first; keep about 5 at most.")),
                    ("type", .string("array")),
                    ("items", object([
                        ("type", .string("object")),
                        ("additionalProperties", .bool(false)),
                        ("required", strings(["at", "text"])),
                        ("properties", object([
                            ("at", object(dateTime)),
                            ("text", object([("type", .string("string")), ("minLength", integer(1))])),
                        ])),
                    ])),
                ])),
            ])),
            ("$defs", object([
                ("session", object([
                    ("type", .string("object")),
                    ("additionalProperties", .bool(false)),
                    ("required", strings(["role", "state", "now", "next"])),
                    ("properties", object([
                        ("role", roleSchema),
                        ("state", object([
                            ("description", .string("working: working on \"now\". waiting: waits for another session or for the user (say which in \"now\" or \"note\"). idle: free, nothing assigned. blocked: cannot go on (say why in \"note\").")),
                            ("enum", strings(["working", "waiting", "idle", "blocked"])),
                        ])),
                        ("now", object([
                            ("description", .string("What it is doing now, in one line (with the name of the change or task, if any). \"idle\" when idle.")),
                            ("type", .string("string")), ("minLength", integer(1)),
                        ])),
                        ("next", stringList("Its queue in order; an empty list when there is none.")),
                        ("note", object([
                            ("description", .string("Optional: a short extra fact (a blocker, a quota, who it waits for).")),
                            ("type", .string("string")),
                        ])),
                        ("updatedAt", object([
                            ("description", .string("Optional: when this session's entry last changed (ISO 8601 with an offset); the board shows its age.")),
                        ] + dateTime)),
                    ])),
                ])),
            ])),
        ])
        return schema.pretty + "\n"
    }

    /// `seed`: a minimal valid board, for when there is none.
    static func seed(writer: String, now: String) -> String {
        var date = "", by = ""
        CrewJSON.writeString(now, to: &date)
        CrewJSON.writeString(writer, to: &by)
        return "{\n  \"$schema\": \"status.schema.json\",\n  \"version\": 1,\n  \"updatedAt\": \(date),\n  \"updatedBy\": \(by),\n  \"sessions\": [],\n  \"owner\": { \"urgent\": [], \"beforeMain\": [], \"optional\": [] }\n}\n"
    }

    private static func object(_ entries: [(String, CrewJSON)]) -> CrewJSON {
        var object = CrewJSON.Object()
        for (key, value) in entries { object.insert(key, value) }
        return .object(object)
    }

    private static func strings(_ values: [String]) -> CrewJSON { .array(values.map { .string($0) }) }
    private static func integer(_ value: UInt64) -> CrewJSON { .number(.unsigned(value)) }
}
