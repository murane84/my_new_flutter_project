package com.ozilane.aluta

import androidx.core.content.FileProvider

/**
 * Shares the downloaded update APK (in the cache folder) with Android's
 * installer. Its own class so its manifest entry never merges with a
 * plugin's FileProvider.
 */
class AlutaUpdateProvider : FileProvider()
