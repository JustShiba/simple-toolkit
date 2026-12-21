import AppKit
import Testing
import ImageIO
@testable import SimpleToolkit

private func sampleImage() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 240, height: 128, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 64, width: 240, height: 64))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 240, height: 64))
    return try #require(context.makeImage())
}

@Test func pixelColorsAndSnapping() throws {
    let map = try #require(PixelMap(try sampleImage()))
    #expect(map.color(CGPoint(x: -1, y: 0)).hex == "#FF0000")
    #expect(map.color(CGPoint(x: 100, y: 66)).hsl == "hsl(240, 100%, 50%)")
    #expect(map.color(CGPoint(x: 500, y: 200)).rgb == "rgb(0, 0, 255)")
    #expect(map.snap(CGPoint(x: 40, y: 61), radius: 5) == CGPoint(x: 40, y: 64))
}

@Test func imageExports() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("source.png")
    let writer = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try sampleImage(), nil)
    #expect(CGImageDestinationFinalize(writer))
    let original = try Data(contentsOf: file)
    let pipeline = ImagePipeline()
    let preview = try await pipeline.preview(.file(file))
    #expect(preview.size == CGSize(width: 240, height: 128))
    let crop = CGRect(x: 0, y: 0, width: 1, height: 0.5)
    for format in ImageFormat.available {
        let recipe = ImageRecipe(format: format, quality: 72, maxSide: format == .ico ? 64 : 120, crop: crop)
        let count = try await pipeline.byteCount(.file(file), recipe: recipe)
        #expect(count > 0)
        let url = try await pipeline.export(.file(file), recipe: recipe, to: folder)
        #expect(url != file)
        let result = try await pipeline.preview(.file(url))
        #expect(result.size == recipe.outputSize(preview.size), "\(format)")
        let (actualBytes, rendered) = try await pipeline.inspect(.file(file), recipe: recipe, showResult: true)
        #expect(actualBytes > 0 && rendered?.width == Int(result.size.width))
        if format == .webp || format == .webpLossless {
            #expect(url.pathExtension == "webp")
            #expect(try Data(contentsOf: url)[8..<12] == Data("WEBP".utf8))
        }
        let map = try #require(PixelMap(result.image))
        #expect(map.color(CGPoint(x: 40, y: format == .ico ? 32 : 10)).r > 200, "\(format)")
        print("ImageIO \(format.rawValue) OK")
    }
    let next = try await pipeline.export(.file(file), recipe: ImageRecipe(format: .png), to: folder)
    #expect(next.lastPathComponent == "source 3.png")
    #expect(try Data(contentsOf: file) == original)
    let rotated = folder.appendingPathComponent("rotated.jpg")
    let jpeg = try #require(CGImageDestinationCreateWithURL(rotated as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(jpeg, try sampleImage(), [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(jpeg))
    let rotatedInfo = try await pipeline.preview(.file(rotated))
    #expect(rotatedInfo.size == CGSize(width: 128, height: 240))
    #expect(rotatedInfo.image.width == 128)
    let copy = try await pipeline.export(.file(rotated), recipe: ImageRecipe(format: .png), to: folder)
    #expect(try await pipeline.preview(.file(copy)).size == rotatedInfo.size)
}

@Test @MainActor func timerRestoresPowerStateOnlyOnce() {
    let domain = UUID().uuidString
    let d = UserDefaults(suiteName: domain)!
    defer { d.removePersistentDomain(forName: domain) }
    let service = AwakeService(d)
    var starts = 0, stops = 0
    service.acquire = { display in starts += 1; return 42 }
    service.release = { token in if token == 42 { stops += 1 } }
    service.setRunning(true)
    service.setRunning(true)
    #expect(service.end != nil)
    service.setRunning(false)
    service.setRunning(false)
    #expect(service.end == nil && starts == 1 && stops == 1)
    d.set(20, forKey: "awake.limit")
    #expect(service.lowPower(PowerInfo(level: 20, charging: false, plugged: false)))
    #expect(!service.lowPower(PowerInfo(level: 15, charging: false, plugged: true)))
}

@Test func counterRates() {
    let a = HostCounters(ticks: [100, 100, 100, 0], incoming: 250, outgoing: 100, time: 1)
    let b = HostCounters(ticks: [125, 125, 150, 0], incoming: 450, outgoing: 500, time: 3)
    let change = b.since(a)
    #expect(change.cpu == 50 && change.down == 100 && change.up == 200)
    #expect(a.since(a).cpu == 0)
}

@Test @MainActor func serviceActivationAndFinderInput() throws {
    _ = NSApplication.shared
    let domain = UUID().uuidString
    let d = UserDefaults(suiteName: domain)!
    defer { d.removePersistentDomain(forName: domain) }
    let access = Access(defaults: d, clipboardCheck: { true }, screenCheck: { false }, check: { true })
    let toolkit = Toolkit(defaults: d, access: access)
    #expect(!toolkit.authorized(toolkit.windows) && !toolkit.authorized(toolkit.ruler))
    #expect(toolkit.authorized(toolkit.images))
    #expect(toolkit.services.flatMap(\.bindings).allSatisfy { $0.shortcut.validationError == nil })
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let urls = ["a.png","b.jpg"].map { URL(fileURLWithPath: "/tmp/" + $0) }
    #expect(board.writeObjects(urls as [NSURL]))
    #expect(ImageService.files(board) == urls)
    #expect(toolkit.images.responds(to: NSSelectorFromString("editImages:userData:error:")))
}

@Test func clipboardImageKeepsProcessedSizeAndFallback() async throws {
    let source = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(source, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try sampleImage(), nil)
    #expect(CGImageDestinationFinalize(destination))
    let worker = ImagePipeline()
    let input = ImageInput.clipboard(source as Data)
    #expect(input.url == nil)
    let options = ImageRecipe(format: .jpeg, quality: 75, maxSide: 120,
                              crop: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
    let result = try await worker.clipboardPayload(input, recipe: options)
    #expect(result.files.isEmpty && result.describe().kind == .image)
    #expect(result.items.first?.map(\.type) == ["public.jpeg", "public.png"])
    for flavor in result.items[0] {
        let photo = try await worker.preview(.clipboard(flavor.data))
        #expect(photo.size == CGSize(width: 120, height: 32))
        let map = try #require(PixelMap(photo.image))
        #expect(map.color(CGPoint(x: 40, y: 10)).b > 200)
    }
    let png = try await worker.clipboardPayload(input, recipe: ImageRecipe(format: .png))
    #expect(png.items[0].count == 1)
    #expect(try await worker.preview(input).size == CGSize(width: 240, height: 128))
}

@Test func languageSelectionAndCatalogs() throws {
    #expect(AppLanguage.system.resolved(preferred: []) == .en)
    #expect(AppLanguage.system.resolved(preferred: ["de-DE", "ru"]) == .en)
    #expect(AppLanguage.system.resolved(preferred: ["uk-UA"]) == .uk)
    #expect(AppLanguage.system.resolved(preferred: ["ru_BY"]) == .ru)
    #expect(AppLanguage.ru.resolved(preferred: ["en-US"]) == .ru)
    #expect(AppLanguage.uk.resolved(preferred: []) == .uk)
    for (language, active) in [(AppLanguage.en, "Active"), (.uk, "Активні"), (.ru, "Активны")] {
        let bundle = try #require(Localization.bundles[language])
        #expect(bundle.localizedString(forKey: "Активны", value: nil, table: nil) == active)
        let url = try #require(bundle.url(forResource: "Localizable", withExtension: "strings"))
        let strings = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String:String])
        #expect(strings.count > 340)
        for (key, value) in strings {
            #expect(!value.isEmpty && key.components(separatedBy: "%@").count == value.components(separatedBy: "%@").count)
        }
    }
}

@Test func settingExplanationsAcrossLanguages() throws {
    var reference: Set<String>?
    for language in [AppLanguage.ru, .en, .uk] {
        let bundle = try #require(Localization.bundles[language])
        let url = try #require(bundle.url(forResource: "SettingHelp", withExtension: "strings"))
        let copy = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String:String])
        if let reference { #expect(Set(copy.keys) == reference) }
        reference = Set(copy.keys)
        #expect(copy.count >= 64)
        for (key, value) in copy {
            #expect(value != key && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

@Test @MainActor func metricsMigrateAndKeepLastSelection() {
    let domain = UUID().uuidString
    let d = UserDefaults(suiteName: domain)!
    defer { d.removePersistentDomain(forName: domain) }
    #expect(StatsService(d).metrics == [.cpu])
    d.set(2, forKey: "stats.mode")
    let stats = StatsService(d)
    #expect(stats.metrics == [.network])
    stats.setMetric(.network, enabled: false)
    #expect(stats.metrics == [.network])
    stats.setMetric(.gpu, enabled: true)
    stats.setMetric(.disk, enabled: true)
    stats.setMetric(.battery, enabled: true)
    stats.setMetric(.network, enabled: false)
    #expect(StatsService(d).metrics == [.gpu, .disk, .battery])
    d.set([1, 0, 0, 17], forKey: "stats.metrics")
    #expect(StatsService(d).metrics == [.cpu, .memory])
    d.set([], forKey: "stats.metrics")
    d.set(99, forKey: "stats.mode")
    #expect(StatsService(d).metrics == [.cpu])
}

@Test @MainActor func clocksFollowSelectionTimeZoneAndDaylightSaving() {
    let domain = UUID().uuidString
    let d = UserDefaults(suiteName: domain)!
    defer { d.removePersistentDomain(forName: domain) }
    let stats = StatsService(d)
    let winter = Date(timeIntervalSince1970: 1_704_067_200)
    let summer = Date(timeIntervalSince1970: 1_719_792_000)
    #expect(stats.clockReadings(at: winter).isEmpty)
    stats.setMetric(.world, enabled: true)
    #expect(stats.clockReadings(at: winter).map { $0.code } == ["UTC"])
    d.set(1, forKey: "stats.first")
    d.set(8, forKey: "stats.second")
    #expect(stats.clockReadings(at: winter).map { $0.time } == ["00:00", "19:00"])
    #expect(stats.clockReadings(at: summer).map { $0.time } == ["01:00", "20:00"])
    stats.setMetric(.world, enabled: false)
    #expect(stats.clockReadings(at: winter).isEmpty)
    stats.setMetric(.world, enabled: true)
    stats.setMetric(.cpu, enabled: false)
    let restored = StatsService(d)
    #expect(restored.metrics == [.world])
    #expect(restored.clockReadings(at: summer).map { $0.code } == ["LON", "NYC"])
    d.set(8, forKey: "stats.first")
    #expect(restored.clockReadings(at: summer).count == 1)
    d.set(99, forKey: "stats.first")
    #expect(restored.clockReadings(at: summer).map { $0.code } == ["NYC"])
}

@Test func screenSurfacesDoNotBecomeWindows() {
    typealias W = WindowInventory.Candidate
    let frame = CGRect(x: 56, y: 30, width: 1864, height: 965)
    let tab = W(id: 1, frame: frame, title: "Page", visible: true)
    let tools = [
        W(id: 2, frame: CGRect(x: 1220, y: 62, width: 415, height: 84), title: "", visible: false),
        W(id: 3, frame: CGRect(x: 395, y: 15, width: 1246, height: 89), title: "Page", visible: false)
    ]
    let window = WindowInventory.Document(frame: frame, title: "Page")
    #expect(WindowInventory.select(tools + [tab], documents: [window]).ids == [1])
    #expect(WindowInventory.select(tools + [tab], documents: nil).ids == [1])
    let another = W(id: 4, frame: frame, title: "Page", visible: false)
    #expect(WindowInventory.select([another,tab], documents: [window,window]).ids == [1,4])
    #expect(WindowInventory.select([another,tab], documents: [window]).ids == [1])
}

@Test func dockKeepsUntitledAndUncapturableWindowsWithoutDuplicatingCards() {
    let frame = CGRect(x: 80, y: 40, width: 800, height: 600)
    let visible = WindowInventory.Candidate(id: 1, frame: frame, title: "", visible: true)
    let chat = WindowInventory.Document(frame: frame.insetBy(dx: 0, dy: 16), title: "Telegram")
    let other = WindowInventory.Document(frame: frame.offsetBy(dx: 300, dy: 150), title: "Other")
    #expect(WindowInventory.select([visible], documents: []).ids == [1])
    let combined = WindowInventory.select([visible], documents: [chat, other])
    #expect(combined.ids == [1])
    #expect(combined.additional.map(\.title) == ["Other"])
    let missing = WindowInventory.select([], documents: [chat])
    #expect(missing.ids.isEmpty && missing.additional.map(\.title) == ["Telegram"])
    let minimized = WindowInventory.Document(frame: frame, title: "Minimized", minimized: true)
    let onlyVisible = WindowInventory.select([], documents: [chat, minimized], includeHidden: false)
    #expect(onlyVisible.additional.map(\.title) == ["Telegram"])
    let overlay = WindowInventory.Candidate(id: 2, frame: chat.frame, title: "Popup",
                                             visible: true, requiresMatch: true)
    #expect(WindowInventory.select([overlay], documents: []).ids.isEmpty)
    #expect(WindowInventory.select([overlay], documents: [chat]).ids == [2])
}

@Test func cropAndScaleCompose() throws {
    let source = CGSize(width: 1600, height: 900)
    var crop = ImageCrop()
    crop.select(2, in: source)
    let ratio = try #require(crop.ratio(in: source))
    #expect(ImageRecipe(crop: crop.rect).outputSize(source) == CGSize(width: 900, height: 900))
    crop.rect = ImageCrop.drag(from: .zero, to: CGPoint(x: 0.9, y: 0.8), ratio: ratio)
    #expect(ImageRecipe.full.contains(crop.rect))
    let recipe = ImageRecipe(scalePercent: 50, crop: crop.rect)
    #expect(recipe.outputSize(source) == CGSize(width: 450, height: 450))
    #expect(ImageRecipe(maxSide: 1920, crop: crop.rect).outputSize(source) == CGSize(width: 900, height: 900))
    #expect(ImageRecipe(format: .ico, maxSide: 32).contentSize(source) == CGSize(width: 32, height: 18))
    #expect(ImageFormat.available.contains(.webp) && ImageFormat.available.contains(.webpLossless))
}

@Test @MainActor func finderImportFiltersMixedSelection() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let photo = dir.appendingPathComponent("Мой файл 1.JPEG")
    let icon = dir.appendingPathComponent("icon.webp")
    let inputs = [dir, photo, dir.appendingPathComponent("other.txt"), icon]
    #expect(ImageService.imageFiles(inputs) == [photo, icon])
}
