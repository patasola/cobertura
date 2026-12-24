import CoreLocation
import SwiftUI

enum Estado: String, CaseIterable {
    case ok = "Con datos", lento = "Lento", mal = "Sin datos"
    var color: Color {
        switch self {
        case .ok: return Color(red: 0.12, green: 0.55, blue: 0.31)
        case .lento: return Color(red: 0.95, green: 0.72, blue: 0.02)
        case .mal: return Color(red: 0.84, green: 0.16, blue: 0.22)
        }
    }
}

struct Muestra {
    var t: Double            // segundos desde 1970
    var lat: Double?
    var lon: Double?
    var acc: Double?
    var kmh: Double?
    var ok: Bool
    var ms: Int
    var red: String          // 5G, 4G, 3G, 2G o "Sin red"
    var estimada = false

    var estado: Estado { !ok ? .mal : (ms > 800 ? .lento : .ok) }
    var punto: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
    var linea: String {
        func n(_ v: Double?, _ d: Int) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "" }
        return "\(n(t, 3)),\(n(lat, 6)),\(n(lon, 6)),\(n(acc, 0)),\(n(kmh, 1)),\(ok ? 1 : 0),\(ms),\(red)\n"
    }
    init(t: Double, lat: Double?, lon: Double?, acc: Double?, kmh: Double?, ok: Bool, ms: Int, red: String) {
        self.t = t; self.lat = lat; self.lon = lon; self.acc = acc
        self.kmh = kmh; self.ok = ok; self.ms = ms; self.red = red
    }
    init?(linea: Substring) {
        let c = linea.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard c.count == 8, let t = Double(c[0]), let ms = Int(c[6]) else { return nil }
        self.init(t: t, lat: Double(c[1]), lon: Double(c[2]), acc: Double(c[3]), kmh: Double(c[4]),
                  ok: c[5] == "1", ms: ms, red: c[7])
    }
}

func metros(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: a.latitude, longitude: a.longitude)
        .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

func duracion(_ s: Double) -> String {
    let n = max(0, Int(s.rounded()))
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n % 3600 / 60, n % 60)
                     : String(format: "%d:%02d", n / 60, n % 60)
}

/// Un recorrido es un archivo: <inicio>_<modo>.csv
struct Recorrido: Identifiable, Hashable {
    let url: URL
    let inicio: Date
    let modo: String
    var id: URL { url }
    var titulo: String {
        "\(modo), \(inicio.formatted(.dateTime.locale(Locale(identifier: "es_CO")).day().month(.abbreviated).hour().minute()))"
    }

    static var carpeta: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init(url: URL, inicio: Date, modo: String) { self.url = url; self.inicio = inicio; self.modo = modo }
    init?(url: URL) {
        let p = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard url.pathExtension == "csv", p.count == 2, let s = Double(p[0]) else { return nil }
        self.init(url: url, inicio: Date(timeIntervalSince1970: s), modo: String(p[1]))
    }
    static func nuevo(modo: String) -> Recorrido {
        let s = Int(Date().timeIntervalSince1970)
        return Recorrido(url: carpeta.appendingPathComponent("\(s)_\(modo).csv"),
                         inicio: Date(timeIntervalSince1970: Double(s)), modo: modo)
    }
    static func todos() -> [Recorrido] {
        let f = (try? FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)) ?? []
        return f.compactMap { Recorrido(url: $0) }.sorted { $0.inicio > $1.inicio }
    }

    /// Lee las muestras y completa posiciones entre dos lecturas del GPS (túneles, semáforos)
    func muestras() -> [Muestra] {
        guard let texto = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var a = texto.split(separator: "\n").compactMap { Muestra(linea: $0) }.sorted { $0.t < $1.t }
        var i = 0
        while i < a.count {
            if a[i].lat != nil { i += 1; continue }
            var j = i
            while j < a.count && a[j].lat == nil { j += 1 }
            if i > 0, j < a.count, let p = a[i - 1].punto, let q = a[j].punto {
                let t0 = a[i - 1].t, dt = a[j].t - t0
                if dt > 0, dt <= 180 || metros(p, q) < 100 {
                    for k in i..<j {
                        let f = (a[k].t - t0) / dt
                        a[k].lat = p.latitude + (q.latitude - p.latitude) * f
                        a[k].lon = p.longitude + (q.longitude - p.longitude) * f
                        a[k].estimada = true
                    }
                }
            }
            i = j
        }
        return a
    }

    /// CSV para Excel en español: punto y coma, coma decimal
    func exportar(_ a: [Muestra]) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func n(_ v: Double?, _ d: Int) -> String {
            v.map { String(format: "%.\(d)f", $0).replacingOccurrences(of: ".", with: ",") } ?? ""
        }
        var s = "\u{FEFF}fecha_hora;modo;latitud;longitud;ubicacion_estimada;precision_m;velocidad_kmh;con_datos;respuesta_ms;red;estado\r\n"
        for m in a {
            let c: [String] = [f.string(from: Date(timeIntervalSince1970: m.t)), modo, n(m.lat, 6), n(m.lon, 6),
                               m.estimada ? "1" : "0", n(m.acc, 0), n(m.kmh, 1), m.ok ? "1" : "0",
                               String(m.ms), m.red, m.estado.rawValue]
            s += c.joined(separator: ";") + "\r\n"
        }
        f.dateFormat = "yyyy-MM-dd_HHmm"
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("cobertura_\(f.string(from: inicio)).csv")
        do { try s.write(to: u, atomically: true, encoding: .utf8); return u } catch { return nil }
    }
}
