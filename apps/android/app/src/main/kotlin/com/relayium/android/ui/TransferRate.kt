package com.relayium.android.ui

import android.os.SystemClock
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.relayium.android.R
import kotlinx.coroutines.delay

internal class RateSamples(private val start: Long, private val initial: Long) {
    private var last = start
    private var high = initial
    var peak = 0.0
        private set
    val points = ArrayDeque<Double>()
    val average get() = (high - initial) * 1000.0 / maxOf(1, last - start)

    fun sample(now: Long, bytes: Long) {
        if (now <= last) return
        val rate = maxOf(0L, bytes - high) * 1000.0 / (now - last)
        last = now
        high = maxOf(high, bytes)
        peak = maxOf(peak, rate)
        if (points.size == 60) points.removeFirst()
        points.addLast(rate)
    }
}

@Composable
internal fun TransferRate(bytes: Long, total: Long, operation: Any = total) {
    val current by rememberUpdatedState(bytes)
    val stats = remember(operation, total) { RateSamples(SystemClock.elapsedRealtime(), bytes) }
    var expanded by remember(stats) { mutableStateOf(false) }
    var rates by remember(stats) { mutableStateOf(emptyList<Double>()) }
    LaunchedEffect(stats) {
        while (true) {
            delay(1000)
            stats.sample(SystemClock.elapsedRealtime(), current)
            rates = stats.points.toList()
        }
    }
    val rate = rates.lastOrNull() ?: 0.0
    val eta = (total - bytes) / maxOf(1.0, rate)
    TextButton(onClick = { expanded = !expanded }) {
        Text(stringResource(R.string.rate_details) +
            (if (rate > 0) " · " + formatBytes(rate.toLong()) + "/s" else "") +
            (if (rate > 0 && eta > 0 && eta < 86400) " · ~" + kotlin.math.ceil(eta).toLong() + "s" else ""))
    }
    if (expanded) {
        Text(stringResource(R.string.rate_summary, formatBytes(stats.average.toLong()), formatBytes(stats.peak.toLong())),
            style = MaterialTheme.typography.bodySmall)
        val color = MaterialTheme.colorScheme.primary
        Canvas(Modifier.fillMaxWidth().height(48.dp)) {
            fun point(i: Int) = Offset(size.width * i / 59f,
                size.height * (1f - (rates[i] / maxOf(1.0, stats.peak)).toFloat()))
            for (i in 1 until rates.size) drawLine(color, point(i - 1), point(i), 2.dp.toPx())
        }
    }
}
