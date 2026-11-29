// SPDX-License-Identifier: GPL-2.0-only
// lidar-assistant: what the grammar (grammar.cc), the spoken answers
// (speech.cc) and the daemon with its actions (lidar-assistant.cc) share.
#pragma once
#include <cstdio>
#include <map>
#include <string>
#include <vector>

// The rules a language needs in code: number words, durations, times of day
// and weekdays (grammar.cc), number words and the form of a time or date in
// answers (speech.cc). Its wording is in the language file.
enum Lang { EN, DE };

// The language file (lang/en.txt): the answers' phrases ("say.*") and the
// grammar's word lists ("words.*"). One language is loaded at a time.
bool load_language(const std::string &path, std::string *error);
bool set_vocabulary(const std::map<std::string, std::string> &file, std::string *error);

// One command: an action of the table in lidar-assistant.cc and its
// arguments, all as text ("seconds" -> "720"). "unmatched" is what the
// grammar does not understand.
struct Action {
	std::string name;
	std::map<std::string, std::string> args;
	std::string str() const;	// "timer_set name=pizza seconds=720"
};

// The local grammar: one utterance as the speech recogniser writes it
Action parse(Lang lang, const std::string &utterance);

// Weekdays as the actions name them, Monday first
extern const char *const DAY_NAMES[7];

// Fixed phrases of the answers: "say.<name>" in the language file, in this
// order in speech.cc's KEYS
enum Phrase {
	P_VOLUME, P_LOUDER, P_QUIETER, P_MUTED, P_UNMUTED, P_NO_VOLUME,
	P_TIMER_SET, P_TIMER_SET_END, P_TIMER, P_TIMER_CANCELLED,
	P_TIMERS_CANCELLED, P_NO_TIMERS, P_NO_SUCH_TIMER, P_SEVERAL_TIMERS,
	P_LEFT, P_LEFT_END, P_TOO_MANY,
	P_ALARM_SET, P_ALARM_CANCELLED, P_ALARMS_CANCELLED, P_NO_ALARMS,
	P_NO_SUCH_ALARM, P_SEVERAL_ALARMS, P_ALARM_AT, P_TIME_PAST, P_NO_CLOCK,
	P_HOUR, P_HOURS, P_MINUTE, P_MINUTES, P_SECOND, P_SECONDS,
	P_TIME, P_DATE, P_DATE_THE,
	P_TODAY, P_TOMORROW, P_ON_DAY, P_EVERY, P_EVERY_DAY, P_WEEKDAYS,
	P_WEEKENDS, P_AND, P_OH, P_AM, P_PM, P_UHR,
	P_PAUSED, P_RESUMED, P_NEXT, P_PREVIOUS, P_FAILED, P_BAD_ARGS,
	P_NOW, P_WITH, P_BETWEEN, P_DEGREE, P_DEGREES, P_MINUS, P_RAIN_CHANCE, P_PERCENT,
	P_NO_PLACE, P_NO_WEATHER,
	// the weather conditions, in the order of enum Condition
	P_CLEAR, P_PARTLY_CLOUDY, P_CLOUDY, P_FOG, P_DRIZZLE, P_RAIN, P_SNOW, P_SHOWERS,
	P_THUNDERSTORM,
	P_COUNT
};

// A spoken answer, built from fixed phrases, number words and names so the
// text-to-speech cache can hold every part but the names. "." ends a
// sentence.
struct Reply {
	Lang lang = EN;
	std::vector<std::string> parts;

	Reply &p(Phrase phrase);
	Reply &word(const std::string &w);	// as given (a timer's name)
	Reply &number(int n);
	Reply &weekday(int day);		// 0 Monday
	Reply &duration(long seconds);		// "one hour and five minutes"
	Reply &clock(int hour, int minute);	// "seven thirty AM", "sieben Uhr dreißig"
	Reply &date(int weekday, int day, int month);	// month 0-11
	Reply &degrees(int celsius);		// "minus one degree", "sieben Grad"
	Reply &degrees(int low, int high);	// "between three and nine degrees"
	Reply &end();				// end of the sentence
	std::string text() const;
};

// Every fixed phrase and number word a Reply can hold, one per line
void list_phrases(Lang lang, FILE *out);

// The weather (weather.cc): what Open-Meteo's forecast API answers, hour by
// hour, and what is said of it. Conditions group the WMO weather codes.
enum Condition {
	C_CLEAR, C_PARTLY_CLOUDY, C_CLOUDY, C_FOG, C_DRIZZLE, C_RAIN, C_SNOW, C_SHOWERS,
	C_THUNDERSTORM, C_COUNT
};
extern const char *const CONDITION_NAMES[C_COUNT];	// "partly_cloudy"
int condition_of(int wmo);	// -1: a code it does not know

struct Weather {
	struct Hour {
		long long time;		// Unix time, on the hour
		double temperature;	// °C at that time; NAN: not given
		int rain;		// precipitation probability in percent of the
					// hour before that time; -1: not given
		int code;		// WMO weather code; -1: not given
	};
	double temperature;	// now; NAN: not given
	int code = -1;		// now
	std::vector<Hour> hours;
};
// The request for the forecast at a place, and its answer; false: the
// answer is not one
std::string weather_url(double latitude, double longitude);
bool parse_weather(const std::string &json, Weather *w);

// The weather of the times in [from, to): temperatures of all of them, the
// condition of those whose hour ends after rest; the chance of rain of the
// hours that end in (from, to] and after rest
struct DayWeather {
	int hours = 0;			// how many there are
	bool temperatures = false;	// low and high are given
	int low = 0, high = 0;		// °C, rounded
	int rain = -1;			// highest chance of rain, percent to the 10; -1: not given
	int condition = -1;		// Condition; -1: not given
};
DayWeather day_weather(const Weather &w, long long from, long long to, long long rest);
