import XCTest

/// En el simulador no hay red celular: todo debe salir "Sin datos".
final class Pruebas: XCTestCase {
    func foto(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = n; a.lifetime = .keepAlways; add(a)
    }
    func testRecorridoEnSegundoPlano() {
        let app = XCUIApplication()
        app.launch()
        foto("1-inicio")
        app.buttons["Iniciar recorrido"].tap()
        let permiso = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if permiso.waitForExistence(timeout: 5) { permiso.buttons.element(boundBy: 1).tap() }
        XCTAssertTrue(app.staticTexts["Sin datos"].waitForExistence(timeout: 15))
        sleep(5)
        foto("2-midiendo")
        XCUIDevice.shared.press(.home)
        sleep(30)
        app.activate()
        sleep(2)
        foto("3-regreso")
        app.buttons["Terminar"].firstMatch.tap()
        sleep(1)
        app.buttons.matching(identifier: "Terminar").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.buttons["Iniciar recorrido"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Recorridos"].tap()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 5))
        app.cells.firstMatch.tap()
        sleep(8)
        foto("4-recorrido")
        app.tabBars.buttons["Acumulado"].tap()
        sleep(8)
        foto("5-acumulado")
    }
}
