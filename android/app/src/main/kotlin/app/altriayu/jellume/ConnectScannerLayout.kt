package app.altriayu.jellume

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

// Keep the center of the rotated camera image aligned with the guide.
internal fun scannerPreview(width: Int, height: Int, imageWidth: Int, imageHeight: Int): Pair<Int, Int> {
    if (minOf(width, height, imageWidth, imageHeight) <= 0) return width to height
    val scale = max(width.toDouble() / imageWidth, height.toDouble() / imageHeight)
    return ceil(imageWidth * scale).toInt() to ceil(imageHeight * scale).toInt()
}

internal fun scannerSide(width: Int, height: Int, density: Float): Float =
    min(min(width, height) * 0.76f, 360f * density)
