// Gives the .dmg file itself UsageTray's icon — the system's disk-image icon
// with the app icon laid over it — so it reads as UsageTray's installer in a
// Downloads folder rather than as one more generic disk image.
//
//   swift scripts/dmg/set-file-icon.swift <app> <dmg>
//
// Finder keeps a custom file icon in the file's extended attributes, which
// survive copying on this Mac, AirDrop and zipping, but not every upload:
// a browser download of the bare .dmg gets the generic icon back. (The
// mounted volume's icon, .VolumeIcon.icns inside the image, always shows.)
import AppKit
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    fatalError("usage: set-file-icon.swift <app> <dmg>")
}

let appIcon = NSWorkspace.shared.icon(forFile: arguments[1])
/// The .dmg type's own icon — a page with a disk on it. The generic
/// `.diskImage` type resolves to a blank page.
let diskIcon = NSWorkspace.shared.icon(for: UTType(filenameExtension: "dmg") ?? .diskImage)

let side: CGFloat = 1024
let composed = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
    diskIcon.draw(in: rect)
    // The app icon over the page's disk emblem, which sits just above the
    // page's middle.
    let appSide = side * 0.58
    let appRect = NSRect(x: (side - appSide) / 2, y: side * 0.21, width: appSide, height: appSide)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = side * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -side * 0.012)
    shadow.set()
    appIcon.draw(in: appRect)
    NSGraphicsContext.current?.restoreGraphicsState()
    return true
}

guard NSWorkspace.shared.setIcon(composed, forFile: arguments[2], options: []) else {
    fatalError("Couldn't set the icon on \(arguments[2])")
}
