// SPDX-License-Identifier: GPL-2.0-only
// lidar-assistant: the weather. Open-Meteo's forecast API
// (open-meteo.com/en/docs) gives it for a place, hour by hour; the hours are
// asked for as Unix times in UTC, so that today and tomorrow are the days of
// the assistant's own time zone (voice timezone), whatever the place's is.
// Weather data by Open-Meteo.com, CC BY 4.0.
#include "assistant.h"

#include <cjson/cJSON.h>

#include <cmath>
#include <cstdio>

const char *const CONDITION_NAMES[C_COUNT] = {
	"clear", "partly_cloudy", "cloudy", "fog", "drizzle", "rain", "snow", "showers",
	"thunderstorm",
};

// The WMO weather interpretation codes (WW) Open-Meteo uses, as its
// documentation lists them
int condition_of(int wmo)
{
	switch (wmo) {
	case 0: case 1:				// clear, mainly clear
		return C_CLEAR;
	case 2:					// partly cloudy
		return C_PARTLY_CLOUDY;
	case 3:					// overcast
		return C_CLOUDY;
	case 45: case 48:			// fog, depositing rime fog
		return C_FOG;
	case 51: case 53: case 55:		// drizzle, freezing drizzle
	case 56: case 57:
		return C_DRIZZLE;
	case 61: case 63: case 65:		// rain, freezing rain
	case 66: case 67:
		return C_RAIN;
	case 71: case 73: case 75: case 77:	// snow fall, snow grains
	case 85: case 86:			// snow showers
		return C_SNOW;
	case 80: case 81: case 82:		// rain showers
		return C_SHOWERS;
	case 95: case 96: case 99:		// thunderstorm, with hail
		return C_THUNDERSTORM;
	}
	return -1;
}

// From the day before (the local day may start before midnight UTC) to the
// day after tomorrow (or end after it): enough for today and tomorrow in
// any time zone. Two decimals are about 1 km: no more of where the Echo is
// than the forecast needs.
std::string weather_url(double latitude, double longitude)
{
	char url[400];

	snprintf(url, sizeof(url),
		 "https://api.open-meteo.com/v1/forecast?latitude=%.2f&longitude=%.2f"
		 "&current=temperature_2m,weather_code"
		 "&hourly=temperature_2m,precipitation_probability,weather_code"
		 "&temperature_unit=celsius&timeformat=unixtime&past_days=1&forecast_days=3",
		 latitude, longitude);
	return url;
}

// A number within [min, max]; missing, null or outside: otherwise
static double number(const cJSON *v, double min, double max, double otherwise)
{
	return cJSON_IsNumber(v) && v->valuedouble >= min && v->valuedouble <= max ? v->valuedouble :
										    otherwise;
}

// The first element of an array, null if it is none
static const cJSON *first(const cJSON *array)
{
	return cJSON_IsArray(array) ? array->child : nullptr;
}

static const cJSON *next(const cJSON *v)
{
	return v ? v->next : nullptr;
}

// Temperatures beyond any on Earth, codes beyond the table's: not given
static const double TEMPERATURE_MAX = 100, CODE_MAX = 99;

bool parse_weather(const std::string &json, Weather *w)
{
	cJSON *root = cJSON_ParseWithLength(json.data(), json.size());
	const cJSON *current = cJSON_GetObjectItemCaseSensitive(root, "current");
	const cJSON *hourly = cJSON_GetObjectItemCaseSensitive(root, "hourly");
	const cJSON *times = cJSON_GetObjectItemCaseSensitive(hourly, "time");
	bool ok = cJSON_IsObject(root) && cJSON_IsArray(times);

	*w = Weather();
	w->temperature = NAN;
	if (ok && cJSON_IsObject(current)) {
		w->temperature = number(cJSON_GetObjectItemCaseSensitive(current, "temperature_2m"),
					-TEMPERATURE_MAX, TEMPERATURE_MAX, NAN);
		w->code = (int)number(cJSON_GetObjectItemCaseSensitive(current, "weather_code"), 0,
				      CODE_MAX, -1);
	}
	// the arrays side by side, each walked once
	const cJSON *t = ok ? times->child : nullptr;
	const cJSON *temperature = first(cJSON_GetObjectItemCaseSensitive(hourly, "temperature_2m"));
	const cJSON *rain = first(cJSON_GetObjectItemCaseSensitive(hourly, "precipitation_probability"));
	const cJSON *code = first(cJSON_GetObjectItemCaseSensitive(hourly, "weather_code"));
	for (; t; t = t->next, temperature = next(temperature), rain = next(rain), code = next(code)) {
		// an hour without its time (between 1970 and 5000): not the answer asked for
		double time = number(t, 0, 1e11, NAN);

		if (std::isnan(time)) {
			ok = false;
			break;
		}
		w->hours.push_back({ (long long)time,
				     number(temperature, -TEMPERATURE_MAX, TEMPERATURE_MAX, NAN),
				     (int)lrint(number(rain, 0, 100, -1)),
				     (int)number(code, 0, CODE_MAX, -1) });
	}
	cJSON_Delete(root);
	return ok;
}

DayWeather day_weather(const Weather &w, long long from, long long to, long long rest)
{
	DayWeather d;
	int count[C_COUNT] = {};
	double low = INFINITY, high = -INFINITY;

	for (const Weather::Hour &h : w.hours) {
		// the chance of rain at a time is that of the hour before it
		if (h.time > from && h.time <= to && h.time > rest && h.rain > d.rain)
			d.rain = h.rain;
		if (h.time < from || h.time >= to)
			continue;
		d.hours++;
		if (!std::isnan(h.temperature)) {
			low = std::fmin(low, h.temperature);
			high = std::fmax(high, h.temperature);
		}
		int c = condition_of(h.code);
		if (c >= 0 && h.time + 3600 > rest)
			count[c]++;
	}
	if (low <= high) {
		d.temperatures = true;
		d.low = (int)lrint(low);
		d.high = (int)lrint(high);
	}
	if (d.rain >= 0)
		d.rain = (d.rain + 5) / 10 * 10;
	// A thunderstorm at any time; else the rain, snow or showers of most
	// hours, if any; else the sky of most hours. A tie: the later one.
	auto most = [&](int first, int last) {
		int best = -1;

		for (int c = first; c <= last; c++)
			if (count[c] && (best < 0 || count[c] >= count[best]))
				best = c;
		return best;
	};
	d.condition = count[C_THUNDERSTORM] ? C_THUNDERSTORM : most(C_DRIZZLE, C_SHOWERS);
	if (d.condition < 0)
		d.condition = most(C_CLEAR, C_FOG);
	return d;
}
