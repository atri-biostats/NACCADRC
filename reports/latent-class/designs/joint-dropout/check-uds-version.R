# Memory and executive scores across UDS versions: battery change or recruitment? ----
#
# The posterior predictive checks show recent enrollees (2016+) scoring worse
# than the models predict. UDS v3 (March 2015) replaced most of the
# neuropsychological battery; the PHC composites are harmonized across
# versions, but imperfect harmonization would leave a calendar-time offset.
# Descriptive tables only (no model fits), for the participants in the joint
# model (data/dropout.RDS):
#   1. recruitment: entry diagnosis, age, education by entry cohort, and the
#      entry score by cohort within entry diagnosis
#   2. calendar time: mean score of cognitively normal participants aged
#      65-80 by visit year (a battery offset shows as a step at 2015)
#   3. within person: change between consecutive visits 0.75-1.5 years apart,
#      for pairs before March 2015, spanning it, and after it. A battery
#      offset shows as a different change across the transition than on
#      either side (difference in differences), within the same people's
#      trajectories, so recruitment cannot explain it.
# Scores are sign flipped (higher = worse), PHC composite units.
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript check-uds-version.R

suppressMessages(library(tidyverse))
options(width = 160, pillar.sigfig = 3)
uds3 <- as.Date("2015-03-01")
ids <- readRDS(file.path("data", "dropout.RDS"))$NACCID
long <- readRDS(file.path("..", "..", "clariti-long-data.RDS")) %>%
  filter(outcome %in% 4:5, NACCID %in% ids) %>%
  mutate(Outcome = if_else(outcome == 4, "Memory", "Executive"),
    Dx = fct_collapse(Dx, Normal = "Normal cognition", `MCI/impaired` = c("MCI", "Impaired-not-MCI",
      "Behavioral impairment only"), Dementia = "Dementia"),
    era = if_else(DATE < uds3, "UDS1/2", "UDS3"),
    year = as.integer(format(DATE, "%Y"))) %>%
  arrange(NACCID, outcome, DATE)
stopifnot(all(tapply(as.character(long$Dx), long$NACCID, n_distinct) == 1))   # Dx is per participant

entry <- long %>% group_by(NACCID, Outcome) %>% slice(1) %>% ungroup() %>%
  mutate(cohort = cut(DATE, as.Date(c("1900-01-01", "2008-01-01", "2015-03-01", "2020-01-01", "2100-01-01")),
    right = FALSE, labels = c("<2008 (UDS1)", "2008-Feb 2015 (UDS2)", "Mar 2015-2019 (UDS3)", "2020+ (UDS3)")))

cat("\n== 1a. Recruitment by entry cohort (executive function entry visit) ==\n")
print(entry %>% filter(Outcome == "Executive") %>% group_by(cohort) %>%
  summarise(n = n(), age = mean(age), educ = mean(EDUC, na.rm = TRUE),
    normal = mean(Dx == "Normal"), mci = mean(Dx == "MCI/impaired"), dementia = mean(Dx == "Dementia")) %>%
  mutate(across(normal:dementia, ~ round(100 * .x))))

cat("\n== 1b. Mean entry score by cohort within diagnosis (n) ==\n")
cat("A recruitment shift moves the diagnosis mix (1a); a battery offset moves the\n",
    "scores within diagnosis, in the same direction for every diagnosis.\n", sep = "")
for (o in c("Memory", "Executive")) {
  cat("\n", o, "\n")
  print(entry %>% filter(Outcome == o) %>% group_by(Dx, cohort) %>%
    summarise(cell = sprintf("%.2f (%d)", mean(Y), n()), .groups = "drop") %>%
    pivot_wider(names_from = cohort, values_from = cell) %>% as.data.frame(), row.names = FALSE)
}

cat("\n== 2. Cognitively normal participants aged 65-80: mean score by visit year (n) ==\n")
print(long %>% filter(Dx == "Normal", age >= 65, age < 80, year >= 2006, year <= 2024) %>%
  group_by(Outcome, year) %>% summarise(m = mean(Y), n = n(), .groups = "drop") %>%
  mutate(cell = sprintf("%.2f (%d)", m, n)) %>% select(-m, -n) %>%
  pivot_wider(names_from = Outcome, values_from = cell) %>% as.data.frame(), row.names = FALSE)

cat("\n== 3. Within-person change between consecutive visits 0.75-1.5 years apart ==\n")
pairs <- long %>% group_by(NACCID, outcome) %>%
  mutate(d = Y - lag(Y), gap = as.numeric(DATE - lag(DATE)) / 365.25, prev = lag(DATE)) %>%
  ungroup() %>% filter(!is.na(d), gap >= 0.75, gap <= 1.5) %>%
  mutate(type = case_when(DATE < uds3 ~ "both UDS1/2", prev >= uds3 ~ "both UDS3", TRUE ~ "spanning"),
    type = factor(type, c("both UDS1/2", "spanning", "both UDS3")),
    near = prev >= uds3 - 3 * 365.25 & DATE < uds3 + 3 * 365.25)   # within 3 years of the change
summ <- function(x) x %>% summarise(n = n(), mean = mean(d), se = sd(d) / sqrt(n()), .groups = "drop")
cat("Pairs within 3 years of March 2015, by baseline diagnosis:\n")
print(pairs %>% filter(near) %>% group_by(Outcome, Dx, type) %>% summ() %>% as.data.frame(), digits = 3)
did <- pairs %>% filter(near) %>% group_by(Outcome, Dx, type) %>% summ() %>%
  select(Outcome, Dx, type, mean, se) %>%
  pivot_wider(names_from = type, values_from = c(mean, se)) %>%
  mutate(offset = `mean_spanning` - (`mean_both UDS1/2` + `mean_both UDS3`) / 2,
    se_offset = sqrt(`se_spanning`^2 + (`se_both UDS1/2`^2 + `se_both UDS3`^2) / 4))
cat("\nOffset at the change: spanning-pair change minus the average of the pairs on\n",
    "either side (positive = scores worse after the change):\n", sep = "")
print(did %>% select(Outcome, Dx, offset, se_offset) %>% mutate(z = offset / se_offset) %>% as.data.frame(),
  digits = 3, row.names = FALSE)
