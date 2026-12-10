package com.comboio.comboio

import android.location.Address
import android.location.Geocoder
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "comboio/geocode",
        ).setMethodCallHandler { call, result ->
            if (call.method != "fromLocationName") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val query = call.argument<String>("query") ?: ""
            val maxResults = call.argument<Int>("maxResults") ?: 6
            val tag = call.argument<String>("locale") ?: "pt-BR"
            val geocoder = Geocoder(this, Locale.forLanguageTag(tag))

            @Suppress("DEPRECATION")
            if (Build.VERSION.SDK_INT < 33 && !Geocoder.isPresent()) {
                result.success(emptyList<Any>())
                return@setMethodCallHandler
            }

            if (Build.VERSION.SDK_INT >= 33) {
                geocoder.getFromLocationName(
                    query,
                    maxResults,
                    object : Geocoder.GeocodeListener {
                        override fun onGeocode(addresses: MutableList<Address>) {
                            result.success(addresses.map { it.toMap() })
                        }

                        override fun onError(errorMessage: String?) {
                            // Sem backend/sem rede: lista vazia faz o Dart
                            // cair para o Nominatim.
                            result.success(emptyList<Any>())
                        }
                    },
                )
            } else {
                try {
                    @Suppress("DEPRECATION")
                    val addresses = geocoder.getFromLocationName(query, maxResults)
                    result.success((addresses ?: emptyList()).map { it.toMap() })
                } catch (e: Exception) {
                    result.success(emptyList<Any>())
                }
            }
        }
    }

    private fun Address.toMap(): Map<String, Any?> = mapOf(
        "latitude" to latitude,
        "longitude" to longitude,
        "addressLines" to if (Build.VERSION.SDK_INT >= 33) {
            (0..getMaxAddressLineIndex()).map { getAddressLine(it) ?: "" }
        } else {
            buildList {
                for (i in 0..4) {
                    val line = try {
                        getAddressLine(i)
                    } catch (e: Exception) {
                        null
                    }
                    if (!line.isNullOrEmpty()) add(line)
                }
            }
        },
        "featureName" to featureName,
        "thoroughfare" to thoroughfare,
        "subThoroughfare" to subThoroughfare,
        "locality" to locality,
        "adminArea" to adminArea,
        "postalCode" to postalCode,
        "countryName" to countryName,
    )
}
