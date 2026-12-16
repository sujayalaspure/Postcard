import AppKit
import MapKit
import SwiftUI
import TLEModels

/// Sheet allowing the user to click anywhere or drag a pin on MapKit to set manual coordinates
/// (`Move`), saved non-destructively in SQLite.
public struct LocationOverrideSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let filename: String
    public let initialCoordinate: Coordinate?
    public let onSave: (Coordinate) -> Void

    @State private var selectedCoordinate: Coordinate
    @State private var recenterToken = 0

    public init(
        filename: String,
        initialCoordinate: Coordinate?,
        onSave: @escaping (Coordinate) -> Void
    ) {
        self.filename = filename
        self.initialCoordinate = initialCoordinate
        self.onSave = onSave
        // Default to India / Goa-ish center when the file currently has no coordinate.
        _selectedCoordinate = State(
            initialValue: initialCoordinate ?? Coordinate(latitude: 15.2993, longitude: 74.1240)
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(PostcardTheme.hairlineBorder)

            LocationPickerMKMapView(
                coordinate: $selectedCoordinate,
                initialCoordinate: initialCoordinate,
                recenterToken: recenterToken
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(PostcardTheme.hairlineBorder)
            footer
        }
        .frame(minWidth: 620, idealWidth: 720, minHeight: 480, idealHeight: 540)
        .background(PostcardTheme.canvasBackground)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Move Location")
                    .font(.headline)
                    .foregroundStyle(PostcardTheme.primaryInk)
                Text("Click anywhere or drag the pin for \(filename). Saved only in SQLite — drive files stay untouched.")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .lineLimit(2)
            }
            Spacer()
            Button {
                recenterToken &+= 1
            } label: {
                Label("Center Pin", systemImage: "scope")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(PostcardTheme.topBarBackground)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(PostcardTheme.routeAccent)
                Text(String(format: "%.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(PostcardTheme.primaryInk)
            }

            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Save Location") {
                onSave(selectedCoordinate)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(PostcardTheme.routeAccent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(PostcardTheme.topBarBackground)
    }
}

private struct LocationPickerMKMapView: NSViewRepresentable {
    @Binding var coordinate: Coordinate
    let initialCoordinate: Coordinate?
    let recenterToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.mapType = .standard
        mapView.showsCompass = true
        mapView.showsZoomControls = true
        mapView.showsScale = true
        mapView.delegate = context.coordinator

        let pin = MKPointAnnotation()
        pin.coordinate = CLLocationCoordinate2D(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        pin.title = "Selected location"
        mapView.addAnnotation(pin)
        context.coordinator.pin = pin

        let span = initialCoordinate == nil
            ? MKCoordinateSpan(latitudeDelta: 12.0, longitudeDelta: 12.0)
            : MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        mapView.setRegion(MKCoordinateRegion(center: pin.coordinate, span: span), animated: false)

        let click = NSClickGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleMapClick(_:))
        )
        click.delaysPrimaryMouseButtonEvents = false
        mapView.addGestureRecognizer(click)
        context.coordinator.mapView = mapView
        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        context.coordinator.parent = self
        if let pin = context.coordinator.pin {
            let current = pin.coordinate
            if abs(current.latitude - coordinate.latitude) > 1e-6
                || abs(current.longitude - coordinate.longitude) > 1e-6 {
                pin.coordinate = CLLocationCoordinate2D(
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                )
            }
        }
        if context.coordinator.lastRecenterToken != recenterToken {
            context.coordinator.lastRecenterToken = recenterToken
            let center = CLLocationCoordinate2D(
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
            mapView.setCenter(center, animated: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: LocationPickerMKMapView
        weak var mapView: MKMapView?
        var pin: MKPointAnnotation?
        var lastRecenterToken = 0

        init(parent: LocationPickerMKMapView) {
            self.parent = parent
        }

        @objc func handleMapClick(_ recognizer: NSClickGestureRecognizer) {
            guard recognizer.state == .ended, let mapView else { return }
            let pt = recognizer.location(in: mapView)
            // Avoid moving the pin if the user clicked directly on an existing annotation view to drag it.
            if let hit = mapView.hitTest(pt), hit is MKAnnotationView || hit.superview is MKAnnotationView {
                return
            }
            let coord = mapView.convert(pt, toCoordinateFrom: mapView)
            pin?.coordinate = coord
            parent.coordinate = Coordinate(latitude: coord.latitude, longitude: coord.longitude)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            let id = "PostcardOverridePin"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.isDraggable = true
            view.canShowCallout = false
            view.markerTintColor = PostcardPalette.nsClay
            view.glyphImage = NSImage(systemSymbolName: "mappin", accessibilityDescription: nil)
            return view
        }

        func mapView(
            _ mapView: MKMapView,
            annotationView view: MKAnnotationView,
            didChange newState: MKAnnotationView.DragState,
            fromOldState oldState: MKAnnotationView.DragState
        ) {
            guard let coord = view.annotation?.coordinate else { return }
            if newState == .ending || newState == .canceling {
                view.dragState = .none
                parent.coordinate = Coordinate(latitude: coord.latitude, longitude: coord.longitude)
            } else if newState == .dragging {
                parent.coordinate = Coordinate(latitude: coord.latitude, longitude: coord.longitude)
            }
        }
    }
}
