import CoreLocation
import CoreTelephony
import Network
import SwiftUI

/// Pide una respuesta mínima de internet SOLO por la red celular, aunque haya Wi-Fi.
final class Sonda {
    private var conexiones: [NWConnection] = []
    private var listo = false
    private let t0 = DispatchTime.now()
    private let fin: (_ ok: Bool, _ ms: Int, _ denegado: Bool) -> Void
    private var denegado = false

    init(fin: @escaping (Bool, Int, Bool) -> Void) { self.fin = fin }

    func empezar() {
        abrir("www.gstatic.com")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if !self.listo { self.abrir("cp.cloudflare.com") } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.terminar(false) }
    }

    private func abrir(_ host: String) {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .cellular
        let c = NWConnection(host: NWEndpoint.Host(host), port: 80, using: p)
        conexiones.append(c)
        c.stateUpdateHandler = { [weak c] estado in
            guard let c else { return }
            switch estado {
            case .ready:
                let pedido = "HEAD /generate_204 HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(pedido.utf8), completion: .contentProcessed { _ in })
                c.receive(minimumIncompleteLength: 12, maximumLength: 1024) { d, _, _, _ in
                    // Exigir el 204 evita contar como "con datos" un portal de saldo agotado
                    if let d, String(decoding: d, as: UTF8.self).contains(" 204") { self.terminar(true) }
                }
            case .waiting:
                if c.currentPath?.unsatisfiedReason == .cellularDenied { self.denegado = true }
            default: break
            }
        }
        c.start(queue: .main)
    }

    private func terminar(_ ok: Bool) {
        if listo { return }
        listo = true
        let ms = Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
        conexiones.forEach { $0.stateUpdateHandler = nil; $0.cancel() }
        conexiones = []
        fin(ok, ms, denegado)
    }
}

final class Medidor: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var midiendo = false
    @Published var ultima: Muestra?
    @Published var total = 0
    @Published var segundosMal = 0
    @Published var distancia = 0.0
    @Published var precision: Double?
    @Published var inicio = Date()
    @Published var aviso: String?

    private let gps = CLLocationManager()
    private let telefonia = CTTelephonyNetworkInfo()
    private var reloj: DispatchSourceTimer?
    private var archivo: FileHandle?
    private var recorrido: Recorrido?
    private var lugar: CLLocation?
    private var ancla: CLLocation?
    private var pendiente: String?

    override init() {
        super.init()
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyBest
        gps.distanceFilter = kCLDistanceFilterNone
        gps.activityType = .otherNavigation
        gps.pausesLocationUpdatesAutomatically = false
    }

    // MARK: Control

    func iniciar(modo: String) {
        switch gps.authorizationStatus {
        case .notDetermined:
            pendiente = modo
            gps.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            arrancar(modo)
        default:
            aviso = "Falta el permiso de ubicación: Ajustes › Privacidad y seguridad › Localización › Cobertura."
        }
    }

    private func arrancar(_ modo: String) {
        guard !midiendo else { return }
        let r = Recorrido.nuevo(modo: modo)
        guard FileManager.default.createFile(atPath: r.url.path, contents: nil),
              let f = try? FileHandle(forWritingTo: r.url) else {
            aviso = "No se pudo crear el archivo del recorrido. Revisa el espacio libre."
            return
        }
        recorrido = r; archivo = f; inicio = Date()
        ultima = nil; total = 0; segundosMal = 0; distancia = 0; precision = nil; lugar = nil; ancla = nil
        aviso = gps.accuracyAuthorization == .reducedAccuracy
            ? "La ubicación está en modo aproximado. Activa Ubicación exacta para Cobertura en Ajustes." : nil
        // La ubicación activa es lo que mantiene viva la app con el iPhone bloqueado
        gps.allowsBackgroundLocationUpdates = true
        gps.showsBackgroundLocationIndicator = true
        gps.startUpdatingLocation()
        midiendo = true
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.medir() }
        t.resume()
        reloj = t
    }

    func terminar() {
        guard midiendo else { return }
        reloj?.cancel(); reloj = nil
        midiendo = false
        gps.stopUpdatingLocation()
        gps.allowsBackgroundLocationUpdates = false
        try? archivo?.close()
        archivo = nil
        if total == 0, let u = recorrido?.url { try? FileManager.default.removeItem(at: u) }
        recorrido = nil
    }

    // MARK: Medición

    private func medir() {
        let ahora = Date()
        let l = lugar.flatMap { ahora.timeIntervalSince($0.timestamp) < 5 ? $0 : nil }
        let red = tecnologia()
        let id = recorrido?.id
        Sonda { [weak self] ok, ms, denegado in
            guard let self, self.midiendo, self.recorrido?.id == id else { return }
            if denegado {
                self.aviso = "Cobertura no tiene permitido usar datos móviles. Actívalo en Ajustes › Datos móviles."
            }
            let kmh = l.flatMap { $0.speed >= 0 ? $0.speed * 3.6 : nil }
            let m = Muestra(t: ahora.timeIntervalSince1970, lat: l?.coordinate.latitude, lon: l?.coordinate.longitude,
                            acc: l?.horizontalAccuracy, kmh: kmh, ok: ok, ms: ms, red: red)
            do { try self.archivo?.write(contentsOf: Data(m.linea.utf8)) }
            catch { self.aviso = "No se están guardando las mediciones. Revisa el espacio libre." }
            self.total += 1
            if !ok { self.segundosMal += 1 }
            if m.t >= (self.ultima?.t ?? 0) { self.ultima = m }
        }.empezar()
    }

    private func tecnologia() -> String {
        let todas = telefonia.serviceCurrentRadioAccessTechnology ?? [:]
        let t = telefonia.dataServiceIdentifier.flatMap { todas[$0] } ?? todas.values.first
        guard let t else { return "Sin red" }
        switch t {
        case CTRadioAccessTechnologyNR, CTRadioAccessTechnologyNRNSA: return "5G"
        case CTRadioAccessTechnologyLTE: return "4G"
        case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyEdge: return "2G"
        default: return "3G"
        }
    }

    // MARK: GPS

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard let modo = pendiente, manager.authorizationStatus != .notDetermined else { return }
        pendiente = nil
        iniciar(modo: modo)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations nuevas: [CLLocation]) {
        guard let l = nuevas.last, l.horizontalAccuracy >= 0 else { return }
        lugar = l
        precision = l.horizontalAccuracy
        guard l.horizontalAccuracy <= 50 else { return }
        guard let a = ancla else { ancla = l; return }
        let d = l.distance(from: a)
        if d > max(5, l.horizontalAccuracy / 2) { distancia += d; ancla = l }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { aviso = "Se quitó el permiso de ubicación." }
    }
}
