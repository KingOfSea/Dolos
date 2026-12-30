import Foundation
import StoreKit

setvbuf(stdout, nil, _IOLBF, 0)
setvbuf(stderr, nil, _IONBF, 0)

@MainActor
func report() async {
    report(await Storefront.current)
    _ = SKPaymentQueue.default().storefront
    try? await Task.sleep(nanoseconds: 800_000_000)
    report(SKPaymentQueue.default().storefront, prefix: "storekit1")
    fputs("END_STOREFRONT\n", stdout)
    fflush(stdout)
    if !CommandLine.arguments.contains("--interactive") { exit(0) }
}

@MainActor
func interactive() {
    Task {
        while let line = readLine(strippingNewline: true) {
            if line == "q" { exit(0) }
            await report()
        }
        exit(0)
    }
    RunLoop.main.run()
}

func report(_ store: Storefront?) {
    if let store {
        print("storekit2_country=\(store.countryCode)")
        print("storekit2_id=\(store.id)")
    } else {
        print("storekit2_country=nil")
        print("storekit2_id=nil")
    }
}

func report(_ store: SKStorefront?, prefix: String) {
    print("\(prefix)_id=\(store?.identifier ?? "nil")")
    fputs("\(prefix)_country=\(store?.countryCode ?? "nil")\n", stdout)
}

Task { @MainActor in
    if CommandLine.arguments.contains("--interactive") {
        interactive()
    } else {
        await report()
    }
}
RunLoop.main.run()
