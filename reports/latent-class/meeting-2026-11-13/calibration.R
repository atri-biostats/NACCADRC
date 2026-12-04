# Mean z of held-out last values by design, outcome and class (from designs/check-last-visit.R)
suppressMessages({library(dplyr); library(tidyr); library(readr)})
res <- readRDS("designs/ppc/last-visit_K3.RDS")
cal <- res %>% group_by(design, Outcome, class_rest) %>%
  summarise(n = n(), mean_z = mean(z), cov90 = mean(abs(pit - 0.5) < 0.45), .groups = "drop")
write_csv(cal, "meeting-2026-11-13/calibration-by-class.csv")
print(cal %>% filter(Outcome %in% c("Memory", "Executive function", "Hippocampal atrophy")) %>%
  mutate(cell = sprintf("%+.2f/%.2f", mean_z, cov90)) %>% select(design, Outcome, class_rest, cell) %>%
  pivot_wider(names_from = class_rest, values_from = cell) %>% arrange(Outcome) %>% as.data.frame(), right = FALSE)
