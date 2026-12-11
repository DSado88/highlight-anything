import Darwin
import Foundation

/// A terminal's character grid, as the kernel reports it for the terminal's tty.
///
/// Terminals do not say where text is on screen, but their text is a grid: line N of
/// the screen text is row N, and a character's column follows from the ones before it.
/// With the grid's size in cells and pixels, any range becomes exact rectangles.
public struct TerminalGrid: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The terminal device this grid was read from, such as "ttys005", when known.
    public var device: String? = nil

    public init(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        self.columns = columns
        self.rows = rows
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// The nearest process, starting at `pid` and going up through its parents, that is
    /// attached to a terminal. A command run by an agent often has no terminal of its own,
    /// while the agent that started it does.
    public static func terminalAncestor(of pid: pid_t) -> pid_t? {
        var current = pid
        for _ in 0..<12 {
            if read(processID: current) != nil { return current }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
            guard proc_pidinfo(current, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
            let parent = pid_t(info.pbsi_ppid)
            guard parent > 1, parent != current else { return nil }
            current = parent
        }
        return nil
    }

    /// The grids of every terminal this user has open, read from their ttys.
    public static func allOpen() -> [TerminalGrid] {
        let devices = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        var grids: [TerminalGrid] = []
        for name in devices where name.hasPrefix("ttys") {
            let descriptor = open("/dev/" + name, O_RDONLY | O_NONBLOCK | O_NOCTTY)
            guard descriptor >= 0 else { continue }
            var window = winsize()
            if ioctl(descriptor, TIOCGWINSZ, &window) == 0, window.ws_col > 0, window.ws_row > 0, window.ws_xpixel > 0, window.ws_ypixel > 0 {
                var grid = TerminalGrid(
                    columns: Int(window.ws_col), rows: Int(window.ws_row), pixelWidth: Int(window.ws_xpixel),
                    pixelHeight: Int(window.ws_ypixel))
                grid.device = name
                grids.append(grid)
            }
            close(descriptor)
        }
        return grids
    }

    private static let openLock = NSLock()
    nonisolated(unsafe) private static var openCache: (at: Date, grids: [TerminalGrid])?

    /// `allOpen()`, re-read at most once a second.
    public static func allOpenRecently() -> [TerminalGrid] {
        openLock.lock()
        defer { openLock.unlock() }
        if let cache = openCache, Date().timeIntervalSince(cache.at) < 1 { return cache.grids }
        let grids = allOpen()
        openCache = (Date(), grids)
        return grids
    }

    /// The terminal device a window is showing: the one open terminal whose size fits it. Nil when
    /// none fits or several do, even several of the same size, since then the device is unknown.
    /// `within`, when known, is the ttys the window's own app says it shows: it narrows windows of the same size.
    public static func device(
        lines: Int, frame: CGRect, scale: CGFloat, padding: CGPoint, among grids: [TerminalGrid], within: Set<String>? = nil
    ) -> String? {
        let fits = grids.filter { grid in
            (within.map { known in grid.device.map(known.contains) ?? false } ?? true)
                && fitting(lines: lines, frame: frame, scale: scale, padding: padding, among: [grid]) != nil
        }
        guard fits.count == 1 else { return nil }
        return fits[0].device
    }

    /// The one grid among `grids` that fits a terminal window: as many rows as its screen text has
    /// lines, and a size that fills its text area to within one cell. Nil when none fits, or when
    /// grids of different shapes would fit, since then the window cannot be told apart.
    public static func fitting(lines: Int, frame: CGRect, scale: CGFloat, padding: CGPoint, among grids: [TerminalGrid]) -> TerminalGrid? {
        guard lines > 0, scale > 0 else { return nil }
        let usableWidth = frame.width - 2 * padding.x
        let usableHeight = frame.height - 2 * padding.y
        let fits = grids.filter { grid in
            guard grid.rows == lines, grid.columns > 0 else { return false }
            let cellWidth = CGFloat(grid.pixelWidth / grid.columns) / scale
            let cellHeight = CGFloat(grid.pixelHeight / grid.rows) / scale
            let width = cellWidth * CGFloat(grid.columns)
            let height = cellHeight * CGFloat(grid.rows)
            return width <= usableWidth + 1 && usableWidth - width < cellWidth + 1
                && height <= usableHeight + 1 && usableHeight - height < cellHeight + 1
        }
        // Identical windows share one shape, and any of them gives the same geometry.
        let shapes = Set(fits.map { [$0.columns, $0.rows, $0.pixelWidth / $0.columns, $0.pixelHeight / $0.rows] })
        return shapes.count == 1 ? fits.first : nil
    }

    /// The grid of the terminal a process is attached to.
    public static func read(processID: pid_t) -> TerminalGrid? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processID]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let device = info.kp_eproc.e_tdev
        guard device != -1, let devicePath = devname(device, S_IFCHR) else { return nil }
        let descriptor = open("/dev/" + String(cString: devicePath), O_RDONLY | O_NONBLOCK | O_NOCTTY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var window = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &window) == 0, window.ws_col > 0, window.ws_row > 0,
            window.ws_xpixel > 0, window.ws_ypixel > 0
        else { return nil }
        var grid = TerminalGrid(
            columns: Int(window.ws_col), rows: Int(window.ws_row), pixelWidth: Int(window.ws_xpixel),
            pixelHeight: Int(window.ws_ypixel))
        grid.device = String(cString: devicePath)
        return grid
    }

    /// How many cells one code point occupies on its own.
    static func cellWidth(_ scalar: Unicode.Scalar) -> Int {
        let properties = scalar.properties
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control: return 0
        default: break
        }
        if scalar.value == 0xFE0F || scalar.value == 0x200D { return 0 }
        if properties.isEmojiPresentation { return 2 }
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
            0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
            0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            // Pictographs are two cells only in emoji presentation, checked above.
            return 2
        default:
            return 1
        }
    }

    /// How many cells one user-visible character occupies. A character can be several code
    /// points (a family emoji, a letter with a combining accent) and still take one or two cells.
    static func cellWidth(_ character: Character) -> Int {
        let scalars = character.unicodeScalars
        // An emoji shown in its picture form is two cells however many code points build it.
        if scalars.contains(where: { $0.value == 0xFE0F }) && scalars.contains(where: { $0.properties.isEmoji }) { return 2 }
        return scalars.map(cellWidth).max() ?? 0
    }

    struct Cell {
        var offset: Int  // UTF-16 offset within the line
        var length: Int  // UTF-16 length
        var column: Int
        var width: Int
        var isBlank: Bool
    }

    static func cells(of line: String) -> [Cell] {
        var cells: [Cell] = []
        var offset = 0
        var column = 0
        for character in line {
            let width = cellWidth(character)
            let length = character.utf16.count
            cells.append(Cell(offset: offset, length: length, column: column, width: width, isBlank: character.isWhitespace))
            offset += length
            column += width
        }
        return cells
    }

    /// The screen's rows, or nil when the text is not this grid's: wrong row count, or a row too wide.
    func rowsOf(_ screen: String) -> [[Cell]]? {
        let lines = screen.components(separatedBy: "\n")
        guard lines.count == rows else { return nil }
        let all = lines.map(Self.cells)
        guard all.allSatisfy({ ($0.last.map { $0.column + $0.width } ?? 0) <= columns }) else { return nil }
        return all
    }

    public enum Edge: Sendable { case start, end }

    /// The UTF-16 offset in the screen text nearest a point: the reverse of `rectangles`.
    /// The point snaps to the closest boundary between two characters on its row, which is
    /// what dragging a highlight's handle needs. Nil when the text does not line up with the grid.
    public func offset(at point: CGPoint, in screen: String, frame: CGRect, scale: CGFloat, padding: CGPoint) -> Int? {
        guard let grid = rowsOf(screen), scale > 0 else { return nil }
        let cellWidth = CGFloat(pixelWidth / columns) / scale
        let cellHeight = CGFloat(pixelHeight / rows) / scale
        guard cellWidth > 0, cellHeight > 0 else { return nil }
        let row = min(rows - 1, max(0, Int(((point.y - frame.minY - padding.y) / cellHeight).rounded(.down))))
        let boundary = max(0, Int(((point.x - frame.minX - padding.x) / cellWidth).rounded()))
        var base = 0
        for cells in grid[..<row] { base += (cells.last.map { $0.offset + $0.length } ?? 0) + 1 }
        for cell in grid[row] where cell.column + cell.width > boundary {
            // A boundary inside a double-width character belongs to whichever side is nearer,
            // so a character is never split.
            let nearerEnd = cell.column + cell.width - boundary < boundary - cell.column
            return base + cell.offset + (nearerEnd ? cell.length : 0)
        }
        return base + (grid[row].last.map { $0.offset + $0.length } ?? 0)
    }

    /// Rectangles covering a UTF-16 range of the screen text, one per row, in the same
    /// coordinates as `frame`. Leading and trailing blanks on each row are left unpainted.
    /// Empty when the text does not line up with the grid, which is a refusal, not a guess.
    public func rectangles(
        for range: TextSpan, in screen: String, frame: CGRect, scale: CGFloat, padding: CGPoint
    ) -> [CGRect] {
        guard let grid = rowsOf(screen), scale > 0 else { return [] }
        // Cells are whole pixels; any remainder is unused space at the right and bottom.
        let cellWidth = CGFloat(pixelWidth / columns) / scale
        let cellHeight = CGFloat(pixelHeight / rows) / scale
        guard cellWidth > 0, cellHeight > 0,
            cellWidth * CGFloat(columns) <= frame.width + 1, cellHeight * CGFloat(rows) <= frame.height + 1
        else { return [] }
        var rects: [CGRect] = []
        var base = 0
        for (row, cells) in grid.enumerated() {
            let length = cells.last.map { $0.offset + $0.length } ?? 0
            defer { base += length + 1 }
            guard range.start < base + length, range.end > base else { continue }
            // Every character the range touches on this row, minus blanks at either end.
            let inside = cells.filter { base + $0.offset < range.end && base + $0.offset + $0.length > range.start && !$0.isBlank && $0.width > 0 }
            guard let first = inside.first, let last = inside.last else { continue }
            rects.append(
                CGRect(
                    x: frame.minX + padding.x + CGFloat(first.column) * cellWidth,
                    y: frame.minY + padding.y + CGFloat(row) * cellHeight,
                    width: CGFloat(last.column + last.width - first.column) * cellWidth, height: cellHeight))
        }
        return rects
    }
}
