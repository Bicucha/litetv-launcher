package com.litetv.launcher

internal data class AmbientClip(
    val id: String,
    val title: String,
    val titleEnglish: String,
    val author: String,
    val license: String,
    val licenseUrl: String,
    val source: String,
    val variants: Map<Int, String>,
) {
    fun url(height: Int): String {
        val picked = variants.keys.filter { it <= height }.maxOrNull() ?: variants.keys.min()
        return variants.getValue(picked)
    }
}

private fun commonsClip(
    id: String,
    ru: String,
    en: String,
    author: String,
    license: String,
    licensePath: String,
    directory: String,
    name: String,
    heights: List<Int>,
): AmbientClip {
    val root = "https://upload.wikimedia.org/wikipedia/commons/transcoded/$directory"
    return AmbientClip(
        id, ru, en, author, license, "https://creativecommons.org/$licensePath/",
        "https://commons.wikimedia.org/wiki/File:$name",
        heights.associateWith { height -> "$root/$name/$name.${height}p.vp9.webm" },
    )
}

internal val ambientCatalog = listOf(
    commonsClip("fire", "Уютный камин", "Fireplace", "FASTILY", "CC BY-SA 4.0",
        "licenses/by-sa/4.0", "0/04", "Fireplace_1_2021-02-14.webm", listOf(480, 720, 1080)),
    commonsClip("fish", "Тропический риф", "Tropical reef", "Kora27", "CC BY-SA 4.0",
        "licenses/by-sa/4.0", "4/4f", "Unterwasserwelt%2C_Korallenriff_im_Roten_Meer_DSCF1654.webm", listOf(480, 720, 1080)),
    commonsClip("ocean", "Морские волны", "Ocean waves", "Rhetos", "CC0 1.0",
        "publicdomain/zero/1.0", "e/e2", "Strandwellenfrequenz_(etwa_0%2C3_Hertz).webm", listOf(480, 720, 1080)),
    commonsClip("beach", "Пляж Шелли", "Shelly Beach", "The No Nonsense Group", "CC BY-SA 4.0",
        "licenses/by-sa/4.0", "7/7d", "DJI_0147_Soothing_South_Coast_Waves.webm", listOf(480, 720, 1080)),
    commonsClip("aurora", "Северное сияние", "Northern lights", "Harriniva Hotels&Safaris", "CC BY 3.0",
        "licenses/by/3.0", "d/df", "Aurora_borealis_timelapse.webm", listOf(480, 720, 1080)),
    commonsClip("rain", "Дождь за окном", "Rain on a window", "Frank Vincentz", "CC BY-SA 3.0",
        "licenses/by-sa/3.0", "1/1f", "Radevormwald_-_Raindrops_on_a_window_08_(1)_ies.webm", listOf(480, 720, 1080)),
    commonsClip("mountains", "Горы", "Mountains", "KlausFoehl", "CC BY-SA 3.0",
        "licenses/by-sa/3.0", "9/93", "Lelex_Crozet_Montoisey01_2016-01-23.webm", listOf(480, 720, 1080)),
    commonsClip("forest", "Лес", "Forest", "Mostafameraji", "CC BY-SA 4.0",
        "licenses/by-sa/4.0", "7/7f", "Forests_in_Iran_09.ogv", listOf(480, 720, 1080)),
    AmbientClip(
        "space", "Млечный Путь", "Milky Way", "mockmoon2000", "CC BY 3.0",
        "https://creativecommons.org/licenses/by/3.0/",
        "https://commons.wikimedia.org/wiki/File:Milky_way_-route_292_shiga_kusatsu_road-_1920x1080.webm",
        mapOf(
            480 to "https://upload.wikimedia.org/wikipedia/commons/transcoded/2/27/Milky_way_-route_292_shiga_kusatsu_road-_1920x1080.webm/Milky_way_-route_292_shiga_kusatsu_road-_1920x1080.webm.480p.vp9.webm",
            1080 to "https://upload.wikimedia.org/wikipedia/commons/2/27/Milky_way_-route_292_shiga_kusatsu_road-_1920x1080.webm",
        ),
    ),
    commonsClip("city", "Ночной город", "Night city", "Editor", "CC BY 3.0",
        "licenses/by/3.0", "c/cd", "City_at_night.webm", listOf(480, 720, 1080)),
)
