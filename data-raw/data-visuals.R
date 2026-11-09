# data-raw/data-visuals.R
# One-off visual: predicted vs. observed RM 8.5 7DADM since the logger went in
# (mid-October 2026). Made to show a client how well the forecast predicts the
# temperatures that were then observed, starting with the next day.
#
# Reads from the whychusData repo (clone it next to this repo, and `git pull`
# it first so the latest forecasts are there):
#   output/model_outputs.csv   the forecasts made each evening
#   input/hydro_vu.csv         the RM 8.5 logger readings (HydroVu)
# Writes two separate images to figure/, and prints the error statistics behind
# them:
#   predicted-vs-observed-7dadm-timeseries.png   next-day forecast vs observed, by date
#   predicted-vs-observed-7dadm-scatter.png      forecast vs observed, by forecast length
#
# Run from anywhere in the project:  source("data-raw/data-visuals.R")

library(dplyr)
library(tidyr)
library(readr)
library(lubridate)
library(zoo)
library(ggplot2)
library(here)

# ── Settings ──────────────────────────────────────────────────────────────────
# First day of the post-install period. The RM 8.5 logger's first HydroVu
# reading is 2026-10-15; the first forecast built on it was issued 2026-10-26.
analysis_start <- as.Date("2026-10-15")

# A day only counts as observed if the logger has a reading for every hour. A
# day with fewer would understate its daily maximum, and so the 7DADM.
min_readings_per_day <- 24

# Forecast lengths shown in the right-hand panel (days ahead)
scatter_leads <- c(1, 3, 7)

tz_local <- "America/Los_Angeles"

# whychusData location: WHYCHUS_DATA_DIR points at its input/ folder (same
# convention as scripts/common.R); output/ is its sibling.
input_dir <- Sys.getenv("WHYCHUS_DATA_DIR",
                        file.path(dirname(here()), "whychusData", "input"))
output_dir <- file.path(dirname(input_dir), "output")
if (!file.exists(file.path(input_dir, "hydro_vu.csv"))) {
  stop("whychusData not found at ", normalizePath(dirname(input_dir), mustWork = FALSE),
       ". Clone it next to this repo, or set WHYCHUS_DATA_DIR to its input/ folder.",
       call. = FALSE)
}

# ── Observed 7DADM from the RM 8.5 logger ─────────────────────────────────────
# Parameter 1 is water temperature (°C). Timestamps are UTC, so take daily
# maxima over Pacific calendar days, then the 7-day mean of those maxima.
obs_daily <- read_csv(file.path(input_dir, "hydro_vu.csv"), show_col_types = FALSE,
                      col_types = cols(.default = col_character())) |>
  filter(parameter_id == "1") |>
  mutate(timestamp = ymd_hms(timestamp, tz = "UTC"),
         value     = as.numeric(value),
         date      = as.Date(timestamp, tz = tz_local)) |>
  group_by(date) |>
  summarise(n_readings = n(), tmax = max(value, na.rm = TRUE), .groups = "drop") |>
  mutate(tmax = if_else(n_readings >= min_readings_per_day, tmax, NA_real_)) |>
  complete(date = seq(min(date), max(date), by = "day")) |>
  arrange(date) |>
  # mean() without na.rm: a missing day anywhere in the window makes it NA
  mutate(observed = rollapply(tmax, width = 7, FUN = mean, fill = NA, align = "right")) |>
  select(date, observed)

last_observed_day <- max(obs_daily$date[!is.na(obs_daily$observed)])

# ── Forecasts, paired with what was then observed ─────────────────────────────
forecasts <- read_csv(file.path(output_dir, "model_outputs.csv"), show_col_types = FALSE) |>
  filter(run_date >= analysis_start, !is.na(pred_7dadm_C)) |>
  transmute(run_date, forecast_date, lead_days,
            predicted = pred_7dadm_C)

paired <- forecasts |>
  inner_join(obs_daily, by = c("forecast_date" = "date")) |>
  filter(!is.na(observed)) |>
  # "assume nothing changes" baseline: the 7DADM observed on the day of the run
  left_join(rename(obs_daily, persistence = observed), by = c("run_date" = "date")) |>
  mutate(error = predicted - observed)

stopifnot("no forecasts overlap with observed 7DADM yet" = nrow(paired) > 0)

stats_by_lead <- paired |>
  group_by(lead_days) |>
  summarise(n = n(),
            bias = mean(error),
            MAE  = mean(abs(error)),
            RMSE = sqrt(mean(error^2)),
            persistence_RMSE = sqrt(mean((persistence - observed)^2, na.rm = TRUE)),
            .groups = "drop")

cat(sprintf("\nForecasts issued %s to %s, checked against observed 7DADM through %s\n",
            format(min(paired$run_date)), format(max(paired$run_date)),
            format(last_observed_day)))
cat("Error = forecast - observed (°C). persistence_RMSE = error of assuming no change from the day of the run.\n\n")
print(stats_by_lead |> mutate(across(c(bias, MAE, RMSE, persistence_RMSE), ~ round(.x, 2))),
      n = Inf)

# ── Figure ────────────────────────────────────────────────────────────────────
col_observed <- "black"
# One colour per forecast length, 1-7 days, blue -> green -> red. Same ramp as
# `lead_colors` in analysis/rm85-rf-delta.Rmd, so leads look the same across plots.
lead_cols <- setNames(colorRampPalette(c("#185FA5", "#4E9F50", "#C93312"))(7), 1:7)
scatter_cols <- lead_cols[as.character(scatter_leads)]

next_day <- paired |> filter(lead_days == 1)
nd_stats <- stats_by_lead |> filter(lead_days == 1)
first_forecast_date <- min(forecasts$forecast_date[forecasts$lead_days == 1])
issued <- paste(format(min(paired$run_date), "%b %d"), "to", format(max(paired$run_date), "%b %d"))

caption_theme <- theme(plot.caption = element_text(size = 8.5, colour = "grey35",
                                                   hjust = 0, lineheight = 1.2),
                       plot.caption.position = "plot",
                       plot.background = element_rect(fill = "white", colour = NA))

# Plot 1: next-day forecast vs observed through time
p_ts <- ggplot() +
  geom_vline(xintercept = first_forecast_date, linetype = "dashed", colour = "grey60") +
  annotate("text", x = first_forecast_date, y = Inf, label = " forecasts begin",
           hjust = 0, vjust = 1.6, size = 3.2, colour = "grey40") +
  geom_line(data = filter(obs_daily, date >= analysis_start, !is.na(observed)),
            aes(date, observed), colour = col_observed, linewidth = 0.9) +
  # thin line from each forecast to the value that was then observed = the miss
  geom_segment(data = next_day, aes(x = forecast_date, xend = forecast_date,
                                    y = predicted, yend = observed),
               colour = lead_cols[["1"]], alpha = 0.5, linewidth = 0.5) +
  geom_point(data = next_day, aes(forecast_date, predicted, fill = "Next-day forecast"),
             shape = 21, size = 3.4, colour = "white", stroke = 0.6) +
  geom_point(data = next_day, aes(forecast_date, observed), colour = col_observed, size = 1.4) +
  scale_fill_manual(values = c("Next-day forecast" = lead_cols[["1"]]), name = NULL) +
  scale_x_date(date_breaks = "3 days", date_labels = "%b %d") +
  labs(title = "RM 8.5 7DADM: next-day forecast vs. what was observed",
       subtitle = sprintf(
         "Black line = observed. Blue points = the forecast made the evening before.  Average miss: %.2f °C  (n = %d days)",
         nd_stats$MAE, nd_stats$n),
       caption = paste0("Forecasts are made each evening; covers forecasts issued ", issued, ". ",
                        "Observed 7DADM is the 7-day average of daily maximum temperatures at the RM 8.5 logger."),
       x = NULL, y = "7DADM (°C)") +
  theme_minimal(base_size = 12) +
  theme(panel.grid.minor = element_blank(), legend.position = "none",
        plot.subtitle = element_text(size = 9.5, colour = "grey25")) +
  caption_theme

# Plot 2: forecast vs observed for several forecast lengths
lead_labels <- stats_by_lead |>
  filter(lead_days %in% scatter_leads) |>
  mutate(label = sprintf("%d day%s ahead: %.2f °C",
                         lead_days, if_else(lead_days == 1, "", "s"), MAE)) |>
  select(lead_days, label)

scatter_dat <- paired |>
  filter(lead_days %in% scatter_leads) |>
  left_join(lead_labels, by = "lead_days") |>
  mutate(label = factor(label, levels = lead_labels$label))

axis_range <- range(c(scatter_dat$observed, scatter_dat$predicted))
label_cols <- setNames(unname(scatter_cols), lead_labels$label)

p_scatter <- ggplot(scatter_dat, aes(observed, predicted, colour = label)) +
  geom_abline(slope = 1, intercept = 0, linetype = "dashed", colour = "grey50") +
  geom_point(size = 2.6, alpha = 0.85) +
  scale_colour_manual(values = label_cols, name = "Average miss") +
  coord_equal(xlim = axis_range, ylim = axis_range) +
  labs(title = "Forecast vs. observed",
       subtitle = "On the dashed line = a perfect forecast",
       caption = paste0("Each point is one forecast checked against what was then observed.\n",
                        "Forecasts issued ", issued, "."),
       x = "Observed 7DADM (°C)", y = "Forecast 7DADM (°C)") +
  theme_minimal(base_size = 12) +
  # Legend sits in the empty upper-left corner (forecast high, observed low)
  theme(panel.grid.minor = element_blank(),
        legend.position = c(0.02, 0.98), legend.justification = c(0, 1),
        legend.background = element_rect(fill = alpha("white", 0.85), colour = NA),
        legend.title = element_text(size = 9, face = "bold"),
        legend.text = element_text(size = 9),
        plot.subtitle = element_text(size = 9.5, colour = "grey25")) +
  caption_theme

# ── Save: one image per plot ──────────────────────────────────────────────────
dir.create(here("figure"), showWarnings = FALSE)
file_ts      <- here("figure", "predicted-vs-observed-7dadm-timeseries.png")
file_scatter <- here("figure", "predicted-vs-observed-7dadm-scatter.png")
ggsave(file_ts,      p_ts,      width = 10,  height = 5.2, dpi = 200, bg = "white")
ggsave(file_scatter, p_scatter, width = 6.5, height = 6.2, dpi = 200, bg = "white")
cat("\nSaved:\n ", file_ts, "\n ", file_scatter, "\n")
