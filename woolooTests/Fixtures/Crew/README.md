Golden fixtures of the pinned Crew helper, written by scripts/crew-fixtures.py.
Do not edit by hand: run the script again. Placeholders: {ROOT} repository, {WORK}
scenario directory, {HELPER} helper, {HC} fake hc, {UUIDn}/{CREWn}/{HEXn}/{TABn} random
ids in order of appearance, {TIME} and {EPOCH} times.

One difference from these goldens is deliberate (#439): the frame wooloo's `wooloo-crew send` types says
`delivered by wooloo-crew send` where `start/hc-calls-messaging.jsonl` has the helper's
`delivered by herdr-crew send`. The golden stays as the pinned helper wrote it, and
`CrewMessagingTests.testSendTypesTheHelpersFrameAndRecordsIt` compares with it after replacing that one phrase.
