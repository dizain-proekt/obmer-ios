import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

// MARK: - Путь плана застройщика: Обрезка → Комнаты → Двери и окна → Высота (0.7.4)

enum DevPlanStep: Int, Equatable {
    case crop = 0
    case trace = 2
    case doors = 4
    case ceiling = 3
}

struct DevPlanFlowStart: Identifiable {
    let id = UUID()
    let step: DevPlanStep
    var focus: DevPlanTraceModel.Focus? = nil
}

/// Обрезка и обводка. Комнаты, двери и высота — шаги одного экрана (`DevPlanTraceView`), поэтому вид плана,
/// «Отменить» и незаконченная комната при переходах не теряются.
struct DevPlanFlow: View {
    let projectId: UUID
    /// «Есть PDF» — заменить план, делает экран объекта (с подтверждением).
    var onReplacePlan: (() -> Void)?
    /// Экран потока показан (автооткрытие обрезки проверяет, что показ не пропал — тест Т7 п. 6).
    var onShown: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var step: DevPlanStep
    private let focus: DevPlanTraceModel.Focus?

    init(projectId: UUID, initialStep: DevPlanStep, focus: DevPlanTraceModel.Focus? = nil, onReplacePlan: (() -> Void)? = nil, onShown: (() -> Void)? = nil) {
        self.projectId = projectId
        self.onReplacePlan = onReplacePlan
        self.onShown = onShown
        self.focus = focus
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        NavigationStack {
            if step == .crop {
                DevPlanCropView(projectId: projectId, onCancel: { dismiss() }, onNext: { step = .trace })
            } else {
                DevPlanTraceView(projectId: projectId, startStep: step == .ceiling ? .height : step == .doors ? .doors : .rooms, focus: focus,
                                 onCrop: { step = .crop }, onClose: { dismiss() },
                                 onReplacePlan: onReplacePlan.map { f in { dismiss(); f() } })
            }
        }
        .onAppear { onShown?() }
    }
}

// MARK: - Шторка «Откуда план?» (§3.2) и выбор страницы PDF (§3.3)

/// Замена плана у готового объекта. Новый объект начинается с полного экрана `PlanSourceView`.
struct DevPlanSourceSheet: View {
    let projectId: UUID
    let onImported: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                DevPlanSourceList(resolveProject: { projectId }) { _ in
                    dismiss()
                    onImported()
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Откуда план?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
        }
    }
}

/// «Фото», «Файл PDF», «Снять буклет» и сама загрузка.
struct DevPlanSourceList: View {
    /// Объект, в который кладём план. Новый создаётся только здесь, когда файл уже открылся:
    /// отменили выбор — пустого объекта нет.
    let resolveProject: () -> UUID?
    let onImported: (UUID) -> Void
    @EnvironmentObject private var store: ProjectStore

    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var showDocScanner = false
    @State private var pendingScannedImage: UIImage?
    @State private var pdfPick: PDFPick?
    @State private var busy = false
    @State private var errorAlert = false

    struct PDFPick: Identifiable {
        let id = UUID()
        let data: Data
        let doc: PDFDocument
    }

    var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if UITestMode.isOn, UITestMode.planPath != nil {
                    // галерею автотест не открывает: картинка плана — из его же папки
                    Button(action: loadTestPhoto) {
                        sourceRow(icon: "photo.on.rectangle", title: "Фото", subtitle: "Скриншот или снимок плана")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("source.photo")
                } else {
                PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                    sourceRow(icon: "photo.on.rectangle",
                              title: "Фото",
                              subtitle: "Скриншот или снимок плана")
                }
                // 0.7.3 (тест Т7 п. 22): без кнопки «С геопозицией» — нам нужны только пиксели плана
                .photosPickerAccessoryVisibility(.hidden, edges: .bottom)
                .buttonStyle(.plain)
                .disabled(busy)
                }

                Button { showFileImporter = true } label: {
                    sourceRow(icon: "folder",
                              title: "Файл PDF",
                              subtitle: "Самый точный вариант")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("source.file")
                .disabled(busy)

                if VNDocumentCameraViewController.isSupported || UITestMode.isOn {
                    Button { showDocScanner = true } label: {
                        sourceRow(icon: "doc.viewfinder",
                                  title: "Снять буклет",
                                  subtitle: "Камерой, прямо сейчас")
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }

                if busy {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Открываю план…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                loadPhoto(item)
            }
            .fileImporter(isPresented: $showFileImporter,
                          allowedContentTypes: [.pdf, .image],
                          allowsMultipleSelection: false) { result in
                handleFile(result)
            }
            .fullScreenCover(item: $pdfPick) { pick in
                DevPlanPDFPageView(doc: pick.doc) { pageIndex in
                    pdfPick = nil
                    Task { await importPDFPage(data: pick.data, doc: pick.doc, pageIndex: pageIndex) }
                }
            }
            .fullScreenCover(isPresented: $showDocScanner, onDismiss: {
                if let img = pendingScannedImage {
                    pendingScannedImage = nil
                    importScannedImage(img)
                }
            }) {
                DocumentScannerView(
                    onScan: { img in
                        pendingScannedImage = img
                        showDocScanner = false
                    },
                    onCancel: {
                        pendingScannedImage = nil
                        showDocScanner = false
                    }
                )
                .ignoresSafeArea()
            }
            .alert("Не удалось открыть файл", isPresented: $errorAlert) {
                Button("Понятно", role: .cancel) {}
            } message: {
                Text("Попробуйте другой файл или сделайте скриншот плана.")
            }
    }

    private func loadTestPhoto() {
        guard let f = UITestMode.planPath, let jpeg = UIImage(contentsOfFile: f)?.jpegData(compressionQuality: 0.95),
              let projectId = resolveProject() else { return }
        store.saveDevPlanSource(projectId, imageJpeg: jpeg)
        onImported(projectId)
    }

    private func sourceRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .card(radius: 18)
        .contentShape(Rectangle())
    }

    private func importScannedImage(_ raw: UIImage) {
        busy = true
        Task {
            defer { busy = false }
            let jpg = await Task.detached(priority: .userInitiated) {
                raw.downscaled(maxSide: 4096).jpegData(compressionQuality: 0.9)
            }.value
            guard let jpg else {
                errorAlert = true
                return
            }
            guard let projectId = resolveProject() else { return }
            store.saveDevPlanSource(projectId, imageJpeg: jpg)
            onImported(projectId)
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) {
        busy = true
        Task {
            defer { busy = false; photoItem = nil }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let raw = UIImage(data: data) else {
                errorAlert = true
                return
            }
            let jpg = await Task.detached(priority: .userInitiated) {
                raw.downscaled(maxSide: 4096).jpegData(compressionQuality: 0.9)
            }.value
            guard let jpg else {
                errorAlert = true
                return
            }
            guard let projectId = resolveProject() else { return }
            store.saveDevPlanSource(projectId, imageJpeg: jpg)
            onImported(projectId)
        }
    }

    private func handleFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        busy = true
        Task {
            defer { busy = false }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                errorAlert = true
                return
            }
            if url.pathExtension.lowercased() == "pdf" || data.prefix(4) == Data("%PDF".utf8) {
                guard let doc = PDFDocument(data: data), doc.pageCount > 0 else {
                    errorAlert = true
                    return
                }
                if doc.pageCount == 1 {
                    await importPDFPage(data: data, doc: doc, pageIndex: 0)
                } else {
                    pdfPick = PDFPick(data: data, doc: doc)
                }
            } else {
                guard let raw = UIImage(data: data) else {
                    errorAlert = true
                    return
                }
                let jpg = await Task.detached(priority: .userInitiated) {
                    raw.downscaled(maxSide: 4096).jpegData(compressionQuality: 0.9)
                }.value
                guard let jpg else {
                    errorAlert = true
                    return
                }
                guard let projectId = resolveProject() else { return }
                store.saveDevPlanSource(projectId, imageJpeg: jpg)
                onImported(projectId)
            }
        }
    }

    private func importPDFPage(data: Data, doc: PDFDocument, pageIndex: Int) async {
        busy = true
        defer { busy = false }
        let pages = doc.pageCount
        let jpg = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let page = doc.page(at: pageIndex) else { return nil }
            return Self.renderPDFPage(page, maxSide: 4096)?.jpegData(compressionQuality: 0.9)
        }.value
        guard let jpg else {
            errorAlert = true
            return
        }
        guard let projectId = resolveProject() else { return }
        store.saveDevPlanSource(projectId, imageJpeg: jpg, originalPDF: data, page: pageIndex + 1, pages: pages)
        onImported(projectId)
    }

    /// Отрисовать страницу PDF в UIImage до 4096 px по длинной стороне.
    nonisolated static func renderPDFPage(_ page: PDFPage, maxSide: CGFloat) -> UIImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 1, box.height > 1 else { return nil }
        let longest = max(box.width, box.height)
        let scale = min(maxSide / longest, 4.0)
        let target = CGSize(width: (box.width * scale).rounded(), height: (box.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: target.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: cg)
        }
    }
}

/// Выбор страницы PDF (§3.3): сетка 2 колонки с миниатюрами.
struct DevPlanPDFPageView: View {
    let doc: PDFDocument
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = 0
    @State private var thumbs: [Int: UIImage] = [:]

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("В файле \(plural(doc.pageCount, "страница", "страницы", "страниц")). Нужна та, где план квартиры.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(0..<doc.pageCount, id: \.self) { i in
                            let on = selected == i
                            Button { selected = i } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Color.white
                                        if let img = thumbs[i] {
                                            Image(uiImage: img).resizable().scaledToFit().padding(4)
                                        } else {
                                            ProgressView()
                                        }
                                    }
                                    .frame(height: 170)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(on ? Color.accentColor : Color.primary.opacity(0.1),
                                                        lineWidth: on ? 3 : 1))
                                    .overlay(alignment: .topTrailing) {
                                        if on {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(Color.accentColor)
                                                .background(Circle().fill(Color.white).padding(2))
                                                .padding(8)
                                        }
                                    }
                                    Text("Стр. \(i + 1)")
                                        .font(.caption.weight(on ? .semibold : .regular))
                                        .foregroundStyle(on ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Выберите страницу")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button { onSelect(selected) } label: {
                    Text("Взять страницу \(selected + 1)")
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
                .background(.bar)
            }
            .task {
                let count = doc.pageCount
                let pdfDoc = doc
                for i in 0..<count {
                    guard !Task.isCancelled else { return }
                    let img = await Task.detached(priority: .utility) {
                        pdfDoc.page(at: i)?.thumbnail(of: CGSize(width: 240, height: 320), for: .mediaBox)
                    }.value
                    guard !Task.isCancelled else { return }
                    if let img { thumbs[i] = img }
                }
            }
        }
    }
}

// MARK: - Подготовка картинки: обрезка и поворот (§3.4)

struct DevPlanCropView: View {
    let projectId: UUID
    let onCancel: () -> Void
    let onNext: () -> Void
    @EnvironmentObject private var store: ProjectStore

    @State private var rawImage: UIImage?
    @State private var rotatedImage: UIImage?
    @State private var rotation = 0
    /// Нормализованная рамка обрезки (0...1 по X и Y в повёрнутой картинке).
    @State private var normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var dragCorner: Corner?
    @State private var startRect: CGRect = .zero
    @State private var dragStartLoc: CGPoint?
    /// Рамку ставит приложение: ищем стены, нашли, не нашли. Человек тронул рамку — больше не двигаем.
    @State private var frameState: FrameState = .searching
    @State private var touched = false
    @State private var search: Task<Void, Never>?
    /// Разбор всего листа при этом повороте: если рамка ничего не режет, обводка берёт его готовым.
    @State private var sheet: (rotation: Int, analysis: DevPlanAnalysis)?
    /// 0.7.3 (тест Т7 п. 12): прерванный системой жест сам возвращает false — сбрасываем ручку.
    @GestureState private var handleLive = false

    private enum Corner { case tl, tr, bl, br }
    private enum FrameState { case searching, found, none, mine }

    private var project: ScanProject? { store.projects.first { $0.id == projectId } }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    Color(.systemGray5)
                    if let img = rotatedImage {
                        let fit = imageFrame(for: img.size, in: geo.size)
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: fit.width, height: fit.height)
                            .position(x: fit.midX, y: fit.midY)
                        cropOverlay(fit: fit, total: geo.size)
                    } else {
                        ProgressView()
                    }
                }
            }
            .clipped()
            card
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .background(Color(.systemGray5).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: onCancel) {
                    HStack(spacing: 3) { Image(systemName: "chevron.left").fontWeight(.semibold); Text("Назад") }
                }
            }
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Обрезка").font(.headline)
                    Text("шаг 1 из 4").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { if rawImage == nil { load() } }
        .onDisappear { search?.cancel() }
        .onChange(of: handleLive) { _, live in
            if !live {
                dragCorner = nil
                dragStartLoc = nil
            }
        }
    }

    /// Карточка той же высоты, что на следующих шагах (макет 0.7.4 §5.1).
    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Оставьте только план").font(.system(size: 18, weight: .bold)).frame(height: 28)
            HStack(spacing: 7) {
                switch frameState {
                case .searching:
                    ProgressView().controlSize(.small)
                    Text("Ищу план на картинке…").foregroundStyle(.secondary)
                case .found:
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                    Text("Рамку поставили сами, проверьте").fontWeight(.semibold)
                case .none, .mine:
                    Image(systemName: "hand.draw").foregroundStyle(Color.accentColor)
                    Text("Потяните углы рамки к плану").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(TraceColors.okText)
            .lineLimit(1)
            .frame(height: 34)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("crop.hint")
            HStack(spacing: 8) {
                cropTile("Повернуть", "rotate.right", id: "crop.rotate") {
                    rotation = (rotation + 90) % 360
                    rotatedImage = rawImage?.rotatedBy(degrees: rotation)
                    touched = false
                    normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                    findFrame()
                }
                cropTile("Вся картинка", "arrow.up.left.and.arrow.down.right", id: "crop.reset") {
                    touched = true
                    frameState = .mine
                    normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                }
            }
            .frame(height: 66)
            Button(action: saveAndNext) { Text("Найти комнаты") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(rotatedImage == nil)
                .accessibilityIdentifier("crop.next")
        }
        .padding(.top, 12)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: DevPlanTraceView.cardHeight, maxHeight: DevPlanTraceView.cardHeight, alignment: .top)
        .background(Color(.systemBackground))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous))
    }

    private func cropTile(_ title: String, _ icon: String, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 19)).foregroundStyle(Color.accentColor)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(TraceColors.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func load() {
        guard let p = project else { return }
        rawImage = store.loadDevPlanImage(p)
        rotation = p.devPlan?.rotation ?? 0
        rotatedImage = rawImage?.rotatedBy(degrees: rotation)
        if let img = rotatedImage, let crop = p.devPlan?.crop, img.size.width > 1, img.size.height > 1 {
            normRect = CGRect(x: crop.minX / img.size.width, y: crop.minY / img.size.height,
                              width: crop.width / img.size.width, height: crop.height / img.size.height)
            touched = true
            frameState = .mine
        } else {
            findFrame()
        }
    }

    /// Рамка — по найденным стенам и табличке площадей + 3 % (тест Т8-Б п. 43: 4 % от края резали стену и душ).
    private func findFrame() {
        search?.cancel()
        guard let img = rotatedImage, let cg = img.cgImage else { frameState = .none; return }
        frameState = .searching
        search = Task {
            let words = await DevPlanOCR.readWords(in: img), digits = DevPlanOCR.digits(from: words), rects = words.map(\.rect)
            let turn = rotation
            let out = await Task.detached(priority: .userInitiated) { () -> (DevPlanAnalysis, CGRect?) in
                let a = DevPlanAnalysis.run(image: cg, digits: digits)
                return (a, a.planBox(words: rects))
            }.value
            guard !Task.isCancelled else { return }
            sheet = (turn, out.0)
            guard !touched else { return }
            guard let b = out.1 else { frameState = .none; return }
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            withAnimation(.easeInOut(duration: 0.25)) {
                normRect = CGRect(x: b.minX / w, y: b.minY / h, width: b.width / w, height: b.height / h)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                frameState = .found
            }
        }
    }

    private func imageFrame(for imgSize: CGSize, in box: CGSize) -> CGRect {
        let pad: CGFloat = 18
        let availW = max(box.width - pad * 2, 10)
        let availH = max(box.height - pad * 2, 10)
        let k = min(availW / max(imgSize.width, 1), availH / max(imgSize.height, 1))
        let w = imgSize.width * k
        let h = imgSize.height * k
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    private func cropOverlay(fit: CGRect, total: CGSize) -> some View {
        let rect = CGRect(x: fit.minX + normRect.minX * fit.width,
                          y: fit.minY + normRect.minY * fit.height,
                          width: normRect.width * fit.width,
                          height: normRect.height * fit.height)
        return ZStack {
            // затемнение снаружи 38 %
            Path { p in
                p.addRect(CGRect(origin: .zero, size: total))
                p.addRect(rect)
            }
            .fill(Color.black.opacity(0.38), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // рамка и сетка 3×3
            Rectangle()
                .stroke(Color.white, lineWidth: 2)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            // 4 уголка
            cornerHandle(.tl, at: CGPoint(x: rect.minX, y: rect.minY), fit: fit)
            cornerHandle(.tr, at: CGPoint(x: rect.maxX, y: rect.minY), fit: fit)
            cornerHandle(.bl, at: CGPoint(x: rect.minX, y: rect.maxY), fit: fit)
            cornerHandle(.br, at: CGPoint(x: rect.maxX, y: rect.maxY), fit: fit)
        }
    }

    private func cornerHandle(_ corner: Corner, at pt: CGPoint, fit: CGRect) -> some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 26, height: 26)
            .overlay(Circle().stroke(Color.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.25), radius: 4)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(pt)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($handleLive) { _, live, _ in live = true }
                    .onChanged { v in
                        // новое касание (в том числе после прерванного) — рамка считается от текущей
                        if dragCorner != corner || dragStartLoc != v.startLocation {
                            dragCorner = corner
                            dragStartLoc = v.startLocation
                            startRect = normRect
                            touched = true
                            frameState = .mine
                        }
                        let dx = v.translation.width / max(fit.width, 1)
                        let dy = v.translation.height / max(fit.height, 1)
                        let minS: CGFloat = 0.12
                        var r = startRect
                        switch corner {
                        case .tl:
                            let nx = min(max(0, startRect.minX + dx), startRect.maxX - minS)
                            let ny = min(max(0, startRect.minY + dy), startRect.maxY - minS)
                            r = CGRect(x: nx, y: ny, width: startRect.maxX - nx, height: startRect.maxY - ny)
                        case .tr:
                            let mx = max(min(1, startRect.maxX + dx), startRect.minX + minS)
                            let ny = min(max(0, startRect.minY + dy), startRect.maxY - minS)
                            r = CGRect(x: startRect.minX, y: ny, width: mx - startRect.minX, height: startRect.maxY - ny)
                        case .bl:
                            let nx = min(max(0, startRect.minX + dx), startRect.maxX - minS)
                            let my = max(min(1, startRect.maxY + dy), startRect.minY + minS)
                            r = CGRect(x: nx, y: startRect.minY, width: startRect.maxX - nx, height: my - startRect.minY)
                        case .br:
                            let mx = max(min(1, startRect.maxX + dx), startRect.minX + minS)
                            let my = max(min(1, startRect.maxY + dy), startRect.minY + minS)
                            r = CGRect(x: startRect.minX, y: startRect.minY, width: mx - startRect.minX, height: my - startRect.minY)
                        }
                        normRect = r
                    }
                    .onEnded { _ in
                        dragCorner = nil
                        dragStartLoc = nil
                    }
            )
    }

    private func saveAndNext() {
        guard let img = rotatedImage else { return }
        let pxRect: CGRect? = (normRect.minX <= 0.005 && normRect.minY <= 0.005 && normRect.width >= 0.99 && normRect.height >= 0.99)
            ? nil
            : CGRect(x: (normRect.minX * img.size.width).rounded(),
                     y: (normRect.minY * img.size.height).rounded(),
                     width: (normRect.width * img.size.width).rounded(),
                     height: (normRect.height * img.size.height).rounded())
        store.updateDevPlan(projectId) { dp in
            dp.rotation = rotation
            dp.crop = pxRect
            dp.cropConfirmed = true
        }
        // лист уже прочитан целиком — обводка открывается сразу, без второго чтения
        if let s = sheet, s.rotation == rotation, let key = project?.devPlan?.labelsKey,
           let a = pxRect == nil ? (s.analysis.confirmed ? s.analysis : nil) : s.analysis.cropped(to: pxRect ?? .zero) {
            store.savePlanReading(projectId, a, key: key)
        }
        onNext()
    }
}
