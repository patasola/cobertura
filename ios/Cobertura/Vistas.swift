import MapKit
import SwiftUI

@main
struct CoberturaApp: App {
    @StateObject private var medidor = Medidor()
    var body: some Scene {
        WindowGroup {
            TabView {
                VistaMedir().tabItem { Label("Medir", systemImage: "dot.radiowaves.left.and.right") }
                VistaLista().tabItem { Label("Recorridos", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                VistaAcumulado().tabItem { Label("Acumulado", systemImage: "square.grid.3x3.fill") }
            }
            .environmentObject(medidor)
            .environment(\.locale, Locale(identifier: "es_CO"))
        }
    }
}

// MARK: - Medir

struct VistaMedir: View {
    @EnvironmentObject var m: Medidor
    @AppStorage("modo") private var modo = "TransMilenio"
    @State private var confirmar = false
    private let modos = ["TransMilenio", "Flota", "Bus", "Carro", "Corriendo", "Caminando"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if m.midiendo { tarjeta } else { inicio }
                    if let a = m.aviso {
                        Text(a).frame(maxWidth: .infinity, alignment: .leading).padding()
                            .background(Color.yellow.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding()
            }
            .navigationTitle("Cobertura")
        }
    }

    private var inicio: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("¿En qué vas?")
                Spacer()
                Picker("¿En qué vas?", selection: $modo) { ForEach(modos, id: \.self) { Text($0) } }
            }
            Button { m.iniciar(modo: modo) } label: {
                Text("Iniciar recorrido").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.borderedProminent)
            Text("Puedes bloquear el iPhone o usar otras apps mientras mide. Solo no cierres Cobertura deslizándola hacia arriba.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var tarjeta: some View {
        let e = m.ultima?.estado
        return VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Text(e?.rawValue ?? "Esperando…").font(.system(size: 38, weight: .heavy))
                Text(m.ultima.map { $0.ok ? "\($0.red), respondió en \($0.ms) ms" : "\($0.red), sin respuesta de internet" } ?? "Midiendo la conexión")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2), spacing: 14) {
                    TimelineView(.periodic(from: .now, by: 1)) { c in
                        dato(duracion(c.date.timeIntervalSince(m.inicio)), "tiempo")
                    }
                    dato((m.distancia / 1000).formatted(.number.precision(.fractionLength(2))) + " km", "distancia")
                    dato(duracion(Double(m.segundosMal)), "sin datos")
                    dato(m.precision.map { "\(Int($0)) m" } ?? "–", "precisión GPS")
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(e == .lento ? Color.black : Color.white)
            .background(e?.color ?? Color.gray, in: RoundedRectangle(cornerRadius: 18))
            Button(role: .destructive) { confirmar = true } label: {
                Text("Terminar").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent).tint(.red)
            .confirmationDialog("¿Terminar el recorrido?", isPresented: $confirmar, titleVisibility: .visible) {
                Button("Terminar", role: .destructive) { m.terminar() }
                Button("Seguir midiendo", role: .cancel) {}
            }
        }
    }

    private func dato(_ v: String, _ n: String) -> some View {
        VStack(alignment: .leading) { Text(v).font(.title2.bold().monospacedDigit()); Text(n).font(.footnote) }
    }
}

// MARK: - Recorridos

struct VistaLista: View {
    @EnvironmentObject var m: Medidor
    @State private var lista: [Recorrido] = []
    @State private var borrar: Recorrido?

    var body: some View {
        NavigationStack {
            List(lista) { r in
                NavigationLink(value: r) { Text(r.titulo) }
                    .swipeActions { Button("Borrar") { borrar = r }.tint(.red) }
            }
            .overlay { if lista.isEmpty { ContentUnavailableView("Aún no hay recorridos", systemImage: "map") } }
            .navigationTitle("Recorridos")
            .navigationDestination(for: Recorrido.self) { VistaRecorrido(r: $0) }
            .onAppear(perform: cargar)
            .onChange(of: m.midiendo) { cargar() }
            .alert("¿Borrar este recorrido?", isPresented: Binding(get: { borrar != nil }, set: { if !$0 { borrar = nil } }), presenting: borrar) { r in
                Button("Borrar", role: .destructive) { try? FileManager.default.removeItem(at: r.url); cargar() }
                Button("Cancelar", role: .cancel) {}
            } message: { Text($0.titulo) }
        }
    }
    // El recorrido en curso no se lista: su archivo se está escribiendo
    private func cargar() { lista = Recorrido.todos().filter { !(m.midiendo && $0.inicio.timeIntervalSince(m.inicio) > -2) } }
}

struct Linea: Identifiable { let id: Int; let estado: Estado; var puntos: [CLLocationCoordinate2D] }
struct Corte: Identifiable { let id: Int; let hora: Date; let segundos: Double; let metros: Double; let centro: CLLocationCoordinate2D?; let red: String }

struct Analisis {
    var muestras: [Muestra] = [], lineas: [Linea] = [], cortes: [Corte] = [], archivo: URL?

    init(_ r: Recorrido) {
        muestras = r.muestras()
        archivo = r.exportar(muestras)
        var previa: Muestra?
        for m in muestras {
            guard let p = m.punto else { continue }
            let unida = previa.map { m.t - $0.t < 10 } ?? false
            if let u = lineas.last, u.estado == m.estado, unida { lineas[lineas.count - 1].puntos.append(p) }
            else {
                var ini: [CLLocationCoordinate2D] = []
                if unida, let q = previa?.punto { ini.append(q) }
                lineas.append(Linea(id: lineas.count, estado: m.estado, puntos: ini + [p]))
            }
            previa = m
        }
        var g: [Muestra] = []
        for m in muestras {
            if let u = g.last, m.t - u.t > 10 { cerrar(&g) }
            if m.ok { cerrar(&g) } else { g.append(m) }
        }
        cerrar(&g)
        cortes.sort { $0.segundos > $1.segundos }
    }

    /// Corte: 3 o más mediciones seguidas sin datos
    private mutating func cerrar(_ g: inout [Muestra]) {
        defer { g = [] }
        guard g.count >= 3, let a = g.first, let z = g.last else { return }
        let p = g.compactMap(\.punto)
        let d = zip(p, p.dropFirst()).reduce(0.0) { $0 + metros($1.0, $1.1) }
        let sinRed = g.filter { $0.red == "Sin red" }.count * 2 > g.count
        cortes.append(Corte(id: cortes.count, hora: Date(timeIntervalSince1970: a.t), segundos: z.t - a.t + 1, metros: d,
                            centro: p.isEmpty ? nil : p[p.count / 2], red: sinRed ? "sin red" : "con red, pero sin internet"))
    }

    func porcentaje(_ e: Estado) -> Double {
        muestras.isEmpty ? 0 : Double(muestras.filter { $0.estado == e }.count) / Double(muestras.count)
    }
}

struct VistaRecorrido: View {
    let r: Recorrido
    @State private var a: Analisis?
    @State private var camara: MapCameraPosition = .automatic

    var body: some View {
        VStack(spacing: 0) {
            Map(position: $camara) {
                ForEach(a?.lineas ?? []) { l in
                    MapPolyline(coordinates: l.puntos)
                        .stroke(l.estado.color, style: StrokeStyle(lineWidth: l.estado == .mal ? 9 : 5, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(minHeight: 320)
            List {
                if let a {
                    Section {
                        ForEach(Estado.allCases, id: \.self) { e in
                            HStack {
                                Circle().fill(e.color).frame(width: 12, height: 12)
                                Text(e.rawValue); Spacer()
                                Text(a.porcentaje(e), format: .percent.precision(.fractionLength(1))).monospacedDigit()
                            }
                        }
                    } footer: {
                        Text("\(a.muestras.count) mediciones, \(a.muestras.filter { $0.punto == nil }.count) sin ubicación.")
                    }
                    Section("Cortes más largos") {
                        if a.cortes.isEmpty { Text("No hubo cortes de 3 segundos o más.") }
                        ForEach(a.cortes.prefix(10)) { c in
                            Button {
                                if let p = c.centro { camara = .region(MKCoordinateRegion(center: p, latitudinalMeters: 700, longitudinalMeters: 700)) }
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("\(duracion(c.segundos)) sin datos, unos \(Int(c.metros)) m")
                                    Text("\(c.hora.formatted(date: .omitted, time: .standard)), \(c.red)").font(.footnote).foregroundStyle(.secondary)
                                }
                            }.foregroundStyle(.primary)
                        }
                    }
                } else { ProgressView() }
            }
        }
        .navigationTitle(r.titulo).navigationBarTitleDisplayMode(.inline)
        .toolbar { if let u = a?.archivo { ShareLink(item: u) } }
        .task {
            let r = r
            a = await Task.detached(priority: .userInitiated) { Analisis(r) }.value
        }
    }
}

// MARK: - Acumulado

struct Tramo: Identifiable {
    let id: String; let esquinas: [CLLocationCoordinate2D]; var tasas: [Double]
    var falla: Double { tasas.reduce(0, +) / Double(max(1, tasas.count)) }
    var color: Color { falla == 0 ? Estado.ok.color : falla <= 0.25 ? Estado.lento.color : falla <= 0.6 ? .orange : Estado.mal.color }
}

/// Cada recorrido pesa igual en un tramo: esperar en un semáforo no lo infla
func acumular(lado: Double, modo: String) -> [Tramo] {
    var total: [String: Tramo] = [:]
    for r in Recorrido.todos() where modo == "Todos" || r.modo == modo {
        var n: [String: (Int, Int)] = [:]
        for m in r.muestras() {
            guard let p = m.punto, (m.acc ?? 0) <= max(50, lado) else { continue }
            let alto = lado / 111_320
            let y = (p.latitude / alto).rounded(.down), lat = y * alto
            let ancho = lado / (111_320 * cos((lat + alto / 2) * .pi / 180))
            let x = (p.longitude / ancho).rounded(.down), lon = x * ancho
            let k = "\(Int(y))_\(Int(x))"
            let v = n[k] ?? (0, 0)
            n[k] = (v.0 + 1, v.1 + (m.ok ? 0 : 1))
            if total[k] == nil {
                total[k] = Tramo(id: k, esquinas: [
                    .init(latitude: lat, longitude: lon), .init(latitude: lat + alto, longitude: lon),
                    .init(latitude: lat + alto, longitude: lon + ancho), .init(latitude: lat, longitude: lon + ancho)], tasas: [])
            }
        }
        for (k, v) in n { total[k]?.tasas.append(Double(v.1) / Double(v.0)) }
    }
    return Array(total.values)
}

struct VistaAcumulado: View {
    @State private var lado = 50.0
    @State private var modo = "Todos"
    @State private var tramos: [Tramo] = []
    private let modos = ["Todos", "TransMilenio", "Flota", "Bus", "Carro", "Corriendo", "Caminando"]
    private let escala: [(String, Color)] = [("Sin fallas", Estado.ok.color), ("Hasta 25 %", Estado.lento.color), ("25 a 60 %", .orange), ("Más de 60 %", Estado.mal.color)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack {
                    Picker("Modo", selection: $modo) { ForEach(modos, id: \.self) { Text($0) } }
                    Spacer()
                    Picker("Tramo", selection: $lado) {
                        ForEach([25.0, 50, 100, 250], id: \.self) { Text("Tramos de \(Int($0)) m") }
                    }
                }.padding(.horizontal)
                Map {
                    ForEach(tramos) { t in
                        MapPolygon(coordinates: t.esquinas).foregroundStyle(t.color.opacity(0.65))
                    }
                }
                Text("Porcentaje de mediciones sin datos en cada tramo").font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    ForEach(escala, id: \.0) { e in
                        HStack(spacing: 4) { Circle().fill(e.1).frame(width: 10, height: 10); Text(e.0).font(.caption) }
                    }
                }.padding(.bottom, 8)
            }
            .navigationTitle("Acumulado").navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: cargar)
            .onChange(of: lado) { cargar() }
            .onChange(of: modo) { cargar() }
        }
    }
    private func cargar() {
        let l = lado, m = modo
        Task {
            let r = await Task.detached(priority: .userInitiated) { acumular(lado: l, modo: m) }.value
            if l == lado, m == modo { tramos = r }
        }
    }
}
