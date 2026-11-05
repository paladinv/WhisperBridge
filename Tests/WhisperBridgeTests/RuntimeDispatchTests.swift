import Testing

struct RuntimeDispatchTests {
    @Test("Every selectable native family maps to its MLX runtime")
    func engineMapping() {
        #expect(MLXEngine.modelType(for: "moonshine") == "moonshine")
        #expect(MLXEngine.modelType(for: "parakeet") == "parakeet")
        #expect(MLXEngine.modelType(for: "moss") == "moss_transcribe_diarize")
        #expect(MLXEngine.modelType(for: "cohere") == "cohere")
        #expect(MLXEngine.modelType(for: "granite") == "granite_speech")
        #expect(MLXEngine.modelType(for: "canaryQwen") == nil)
    }

    @Test("Speaker timestamps and language adapters normalize runtime output")
    func adapters() {
        let segments = MLXEngine.parseSpeakerTranscript("[0.0][S1] Hello [1.4]\n[1.4][S2] Hi [2.0]")
        #expect(segments.map(\.speaker) == ["S1", "S2"])
        #expect(segments.map(\.text) == ["Hello", "Hi"])
        #expect(MLXEngine.runtimeLanguage("fr", engine: "granite") == "French")
        #expect(MLXEngine.runtimeLanguage("auto", engine: "cohere") == nil)
    }
}
