# Convergence and label-switching checks for one lctjm_v2 fit ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript check-fit.R K sample
#
# Class labels are not constrained in lctjm_v2.stan; all chains start at the
# same mpjlcmm solution, so they should keep the same labeling. This checks
#   1. sampler diagnostics (divergences, tree depth, E-BFMI);
#   2. R-hat and bulk ESS of the class-specific and shared parameters;
#   3. label switching: each class's parameters and size, chain by chain.
#      A chain whose class columns are a permutation of the others' (or that
#      wanders between them) shows up as a large between-chain difference.

suppressMessages({
  library(cmdstanr)
  library(posterior)
  library(tidyverse)
})
args <- commandArgs(trailingOnly = TRUE)
K <- as.integer(args[1]); sample <- args[2]
fit <- readRDS(file.path("fits", sprintf("lctjm_K%d_%s.RDS", K, sample)))
outcomes <- c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory", "Executive function")

message("Sampler diagnostics")
print(fit$diagnostic_summary())

message("\nR-hat and ESS (class-specific and shared parameters)")
s <- fit$summary(c("alpha", "beta_s", "beta_x", "gamma", "sigma_delta", "sigma_y", "tau"),
  "median", "rhat", "ess_bulk")
print(s %>% arrange(desc(rhat)) %>% head(15))
message(sprintf("max R-hat %.3f; min bulk ESS %.0f; parameters with R-hat > 1.01: %d",
  max(s$rhat, na.rm = TRUE), min(s$ess_bulk, na.rm = TRUE), sum(s$rhat > 1.01, na.rm = TRUE)))
d <- fit$summary("delta", "rhat", "ess_bulk")
message(sprintf("delta: max R-hat %.3f, median bulk ESS %.0f",
  max(d$rhat, na.rm = TRUE), median(d$ess_bulk, na.rm = TRUE)))

message("\nClass-specific parameters by chain (posterior medians)")
dr <- fit$draws(c("alpha", "beta_s"), format = "draws_df")
by_chain <- dr %>%
  pivot_longer(-c(.chain, .iteration, .draw), names_to = "par") %>%
  group_by(.chain, par) %>% summarise(median = median(value), .groups = "drop") %>%
  mutate(j = as.integer(str_extract(par, "(?<=\\[)\\d+")),
    k = as.integer(str_extract(par, "\\d+(?=\\])")),
    type = sub("\\[.*", "", par), Outcome = outcomes[j]) %>%
  select(type, Outcome, k, .chain, median) %>%
  pivot_wider(names_from = .chain, names_prefix = "chain ", values_from = median) %>%
  arrange(type, k, Outcome)
print(by_chain, n = Inf)

if (K > 1 && "class_prob" %in% fit$metadata()$stan_variables) {
  message("\nMean posterior class probability by chain (class sizes)")
  cp <- fit$draws("class_prob", format = "draws_df") %>%
    pivot_longer(starts_with("class_prob"), names_to = "par") %>%
    mutate(k = as.integer(str_extract(par, "\\d+(?=\\])"))) %>%
    group_by(.chain, k) %>% summarise(share = mean(value), .groups = "drop") %>%
    pivot_wider(names_from = .chain, names_prefix = "chain ", values_from = share)
  print(cp)
}
