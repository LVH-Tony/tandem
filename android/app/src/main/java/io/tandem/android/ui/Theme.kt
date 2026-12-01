package io.tandem.android.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

object Brand {
    val Indigo = Color(0xFF4652FF)
    val IndigoSoft = Color(0xFF7C86FF)
    val Mint = Color(0xFF12B886)
    val MintSoft = Color(0xFF2FD3A5)
    val Amber = Color(0xFFF59F00)
    val Rose = Color(0xFFE5484D)
}

private val Light = lightColorScheme(
    primary = Brand.Indigo,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE4E6FF),
    onPrimaryContainer = Color(0xFF151A66),
    secondary = Brand.Mint,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFD5F5EA),
    onSecondaryContainer = Color(0xFF053D2C),
    tertiary = Brand.Amber,
    background = Color(0xFFF5F6FA),
    onBackground = Color(0xFF11131A),
    surface = Color(0xFFF5F6FA),
    onSurface = Color(0xFF11131A),
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFFFFFFF),
    surfaceContainer = Color(0xFFEDEFF5),
    surfaceContainerHigh = Color(0xFFE6E8F0),
    onSurfaceVariant = Color(0xFF5B6070),
    outlineVariant = Color(0xFFDDE0EA),
    error = Brand.Rose,
)

private val Dark = darkColorScheme(
    primary = Brand.IndigoSoft,
    onPrimary = Color(0xFF0C0F3D),
    primaryContainer = Color(0xFF262C7A),
    onPrimaryContainer = Color(0xFFE0E2FF),
    secondary = Brand.MintSoft,
    onSecondary = Color(0xFF00281C),
    secondaryContainer = Color(0xFF0E3B2E),
    onSecondaryContainer = Color(0xFFC6F6E5),
    tertiary = Color(0xFFFFC14D),
    background = Color(0xFF0C0E13),
    onBackground = Color(0xFFE9EBF2),
    surface = Color(0xFF0C0E13),
    onSurface = Color(0xFFE9EBF2),
    surfaceContainerLowest = Color(0xFF101319),
    surfaceContainerLow = Color(0xFF151820),
    surfaceContainer = Color(0xFF1A1E27),
    surfaceContainerHigh = Color(0xFF222632),
    onSurfaceVariant = Color(0xFF9CA2B4),
    outlineVariant = Color(0xFF2A2F3C),
    error = Color(0xFFFF6B70),
)

private val Type = Typography(
    displaySmall = TextStyle(fontSize = 34.sp, lineHeight = 40.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.5).sp),
    headlineSmall = TextStyle(fontSize = 24.sp, lineHeight = 30.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp),
    titleLarge = TextStyle(fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold),
    titleMedium = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold),
    bodyLarge = TextStyle(fontSize = 16.sp, lineHeight = 23.sp),
    bodyMedium = TextStyle(fontSize = 14.sp, lineHeight = 20.sp),
    labelLarge = TextStyle(fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium),
    labelMedium = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.3.sp),
)

@Composable
fun TandemTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, typography = Type, content = content)
}
