import XCTest

final class ModelCatalogTests: XCTestCase {
    func testCatalogContainsPinnedUniqueModelsAndAvailabilityGates() {
        XCTAssertFalse(ModelCatalog.models.isEmpty)
        XCTAssertEqual(Set(ModelCatalog.models.map(\.id)).count, ModelCatalog.models.count)
        XCTAssertTrue(ModelCatalog.model(id: ModelCatalog.defaultModelID)?.available == true)
        for model in ModelCatalog.models where model.engine != .canaryQwen {
            XCTAssertEqual(model.revision.count, 40, model.id)
            XCTAssertFalse(model.files.isEmpty, model.id)
            for file in model.files { XCTAssertEqual(file.sha256.count, 64, "\(model.id):\(file.path)") }
        }
        XCTAssertEqual(ModelCatalog.model(id: "moss-transcribe-diarize-0.9b-mlx-5bit")?.available, false)
        XCTAssertEqual(ModelCatalog.model(id: "canary-qwen-2.5b")?.available, false)
    }

    func testRequestedNativeFamiliesAreSelectable() {
        for id in ["moonshine-tiny-english", "parakeet-tdt-0.6b-v3-mlx-8bit", "cohere-transcribe-2b-mlx-4bit", "granite-4.0-1b-speech-mlx-5bit"] {
            XCTAssertEqual(ModelCatalog.model(id: id)?.available, true, id)
        }
    }

    func testNemotronCheckpointAndLimits() throws {
        let model = try XCTUnwrap(ModelCatalog.model(id: "nemotron-3.5-transcribe-iq4-nl"))
        XCTAssertEqual(model.engine, .nemotron)
        XCTAssertEqual(model.downloadBytes, 21_349_066_752)
        XCTAssertEqual(model.minimumMemoryBytes, 32 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(model.maximumDurationSeconds, 3_600)
        XCTAssertEqual(model.files.count, 2)
        XCTAssertEqual(model.files[0].sha256, "0c47d4ab6c783e7606ec03714b354fab0b2052027a7ea1991e7e2d3009c345ad")
    }

    func testDiarizationManifestIsPinnedMinimalAndPathSafe() throws {
        let model = ModelCatalog.diarizationModel
        XCTAssertEqual(model.id, "fluid-audio-diarization")
        XCTAssertEqual(model.repository, "FluidInference/speaker-diarization-coreml")
        XCTAssertEqual(model.revision, "1ed7a662fdc7109e36d822db793ee6eebdaf8594")
        XCTAssertEqual(model.license, "CC BY 4.0")
        XCTAssertEqual(model.files.count, 21)
        XCTAssertEqual(model.downloadBytes, 21_599_417)
        XCTAssertEqual(Set(model.files.map(\.path)).count, model.files.count)
        XCTAssertEqual(Set(model.files.compactMap(\.sourcePath)).count, model.files.count)
        for file in model.files {
            XCTAssertTrue(file.path.hasPrefix("speaker-diarization-coreml/"), file.path)
            XCTAssertNotNil(file.sourcePath, file.path)
            XCTAssertFalse(file.downloadPath.hasPrefix("speaker-diarization-coreml/"), file.downloadPath)
            XCTAssertFalse(file.path.hasPrefix("/"), file.path)
            XCTAssertFalse(file.path.split(separator: "/").contains(".."), file.path)
            XCTAssertFalse(file.downloadPath.hasPrefix("/"), file.downloadPath)
            XCTAssertFalse(file.downloadPath.split(separator: "/").contains(".."), file.downloadPath)
            XCTAssertGreaterThan(file.sizeBytes, 0, file.path)
            XCTAssertEqual(file.sha256.count, 64, file.path)
        }
        let first = try XCTUnwrap(model.files.first)
        let url = try ModelDownloader.downloadURL(for: first, in: model)
        XCTAssertEqual(
            url.absoluteString,
            "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/1ed7a662fdc7109e36d822db793ee6eebdaf8594/Embedding.mlmodelc/analytics/coremldata.bin"
        )
    }
}
