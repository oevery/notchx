import SwiftUI

/// Decorative top flares do not enlarge compact interaction bounds.
struct IslandInteractionShape: Shape {
    var surface: PillShape
    var horizontalInset: CGFloat

    func path(in rect: CGRect) -> Path {
        guard horizontalInset > 0 else { return surface.path(in: rect) }
        var inner = surface
        inner.outwardTopCorners = false
        inner.topCornerRadius = 0
        return inner.path(in: rect.insetBy(dx: horizontalInset, dy: 0))
    }
}

struct PillShape: Shape, Equatable {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var outwardTopCorners = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let maxOuterRadius = min(rect.width, rect.height) / 2
        let top = min(topCornerRadius, maxOuterRadius)
        let bottom = min(bottomCornerRadius, maxOuterRadius)
        if outwardTopCorners {
            return outwardTopCornerPath(in: rect, top: top, bottom: bottom)
        }

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY))

        if top > 0 {
            path.addArc(
                center: CGPoint(x: rect.maxX - top, y: rect.minY + top),
                radius: top,
                startAngle: .degrees(-90),
                endAngle: .degrees(0),
                clockwise: false
            )
        }

        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom))

        if bottom > 0 {
            path.addArc(
                center: CGPoint(x: rect.maxX - bottom, y: rect.maxY - bottom),
                radius: bottom,
                startAngle: .degrees(0),
                endAngle: .degrees(90),
                clockwise: false
            )
        }

        path.addLine(to: CGPoint(x: rect.minX + bottom, y: rect.maxY))

        if bottom > 0 {
            path.addArc(
                center: CGPoint(x: rect.minX + bottom, y: rect.maxY - bottom),
                radius: bottom,
                startAngle: .degrees(90),
                endAngle: .degrees(180),
                clockwise: false
            )
        }

        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + top))

        if top > 0 {
            path.addArc(
                center: CGPoint(x: rect.minX + top, y: rect.minY + top),
                radius: top,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        }

        path.closeSubpath()
        return path
    }

    private func outwardTopCornerPath(in rect: CGRect, top: CGFloat, bottom: CGFloat) -> Path {
        var path = Path()
        let leftWallX = rect.minX + top
        let rightWallX = rect.maxX - top

        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        if top > 0 {
            path.addQuadCurve(
                to: CGPoint(x: leftWallX, y: rect.minY + top),
                control: CGPoint(x: leftWallX, y: rect.minY)
            )
        } else {
            path.addLine(to: CGPoint(x: leftWallX, y: rect.minY))
        }

        path.addLine(to: CGPoint(x: leftWallX, y: rect.maxY - bottom))

        if bottom > 0 {
            path.addQuadCurve(
                to: CGPoint(x: leftWallX + bottom, y: rect.maxY),
                control: CGPoint(x: leftWallX, y: rect.maxY)
            )
        } else {
            path.addLine(to: CGPoint(x: leftWallX, y: rect.maxY))
        }

        path.addLine(to: CGPoint(x: rightWallX - bottom, y: rect.maxY))

        if bottom > 0 {
            path.addQuadCurve(
                to: CGPoint(x: rightWallX, y: rect.maxY - bottom),
                control: CGPoint(x: rightWallX, y: rect.maxY)
            )
        } else {
            path.addLine(to: CGPoint(x: rightWallX, y: rect.maxY))
        }

        path.addLine(to: CGPoint(x: rightWallX, y: rect.minY + top))

        if top > 0 {
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control: CGPoint(x: rightWallX, y: rect.minY)
            )
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }

        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
