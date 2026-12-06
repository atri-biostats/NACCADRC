# Held-out last tau PET scans (designs/check-last-visit.R) by tracer of the
# held-out scan and the scan before: is the tracer-switch bias gone on the
# flortaucipir scale? Aggregates only; groups under 10 suppressed.
# Run from reports/latent-class/: Rscript designs/ppc-ftp/tau-switch-check.R
suppressMessages({library(dplyr)})
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
data("taupetnpdka", package = "NACCADRC", envir = environment())
tau_scans <- taupetnpdka %>% as.data.frame() %>%
  transmute(NACCID, DATE = as.Date(SCANDATE), TRACER = as.character(TRACER)) %>%
  distinct(NACCID, DATE, .keep_all = TRUE)
last2 <- ddl_qz %>% filter(outcome == 3) %>% select(id, NACCID, DATE) %>% mutate(DATE = as.Date(DATE)) %>%
  left_join(tau_scans, by = c("NACCID", "DATE")) %>%
  group_by(id) %>% arrange(DATE, .by_group = TRUE) %>% filter(n() >= 2) %>%
  summarise(prev = nth(TRACER, -2), last = last(TRACER), .groups = "drop") %>%
  mutate(switch = case_when(is.na(prev) | is.na(last) ~ "tracer unknown",
    prev == last ~ paste("same:", last), TRUE ~ paste0("switch: ", prev, " -> ", last)))
src <- function(f, design, label) readRDS(f) %>% filter(as.character(design) == !!design, Outcome == "Tau PET") %>%
  transmute(id, lpd, pit, z, scale = label)
res <- bind_rows(
  src("designs/ppc/last-visit_K3.RDS", "ns2-cur-age-udsc-nwg-bm-te2-teh", "ComBat (cur)"),
  src("designs/ppc-ftp/last-visit_K3.RDS", "ns2-cur-age-udsc-nwg-bm-te2-teh", "FTP (cur, unconverged)"),
  src("designs/ppc-ftp/last-visit_K3.RDS", "ns2-cud-age-udsc-nwg-bm-te2-teh", "FTP (cud, converged)"),
  src("designs/ppc-ftp/last-visit_K3.RDS", "ns2-cud-age-udsc-nwg-bm-te2-teh-trc", "FTP (cud + trc)")) %>%
  left_join(last2, by = "id")
tab <- res %>% group_by(switch, scale) %>%
  summarise(n = n(), mean_z = mean(z), sd_z = sd(z), cov90 = mean(abs(pit - 0.5) < 0.45), lpd = mean(lpd), .groups = "drop")
out <- c(sprintf("Matched held-out tau scans to a tracer: %d of %d",
    sum(!is.na(last2$last) & !is.na(last2$prev)), nrow(last2)), "",
  sprintf("%-38s %-24s %5s %7s %6s %6s %7s", "previous -> held-out scan", "tau scale / fit", "n", "mean_z", "sd_z", "cov90", "lpd"),
  with(tab, ifelse(n < 10, sprintf("%-38s %-24s %5s", switch, scale, "<10"),
    sprintf("%-38s %-24s %5d %7.2f %6.2f %6.2f %7.3f", switch, scale, n, mean_z, sd_z, cov90, lpd))))
writeLines(out, "designs/ppc-ftp/tau-switch-check.txt")
