# Build the long-format data for lcmm-clariti-model-comparison.qmd ----
# (latent-class: hippocampal ICV adjustment estimated within MRI source
# in cognitively normal participants; otherwise as in ../latent-class)
#
# Run from reports/latent-class/:
#   Rscript build-data.R
#
# Reuses the shared data preparation in vignettes/_basic-summaries-data.qmd
# (also used by the basic-summaries vignette and the CLARiTI slides), so this
# analysis sees the same harmonized data:
#   - hippocampal volume from SCAN/CLARiTI (HIPPOCAMPUS) and legacy mixed
#     protocol MRI (HIPPOVOL), with implausible volumes set to NA, and ICV from
#     ESTIMATEDTOTALINTRACRANIALVOL / 1000 or NACCICV (cm3);
#   - amyloid PET centiloids (latest processing per scan);
#   - tau PET meta-temporal SUVR on the flortaucipir scale (taupetnpdka
#     METATEMPORALSUVR_FTP; case-mix-weighted equipercentile linking);
#   - PHC harmonized cognition dated by UDS visit;
#   - BIRTHDATE from the package (BIRTHYR, BIRTHMO, day 15).
# Requires the installed NACCADRC package (release 75 or later).

suppressMessages({
  library(tidyverse)
  library(data.table)
})

shared <- file.path("..", "..", "vignettes", "_basic-summaries-data.qmd")
shared_r <- tempfile(fileext = ".R")
knitr::purl(shared, output = shared_r, quiet = TRUE)
source(shared_r)  # defines dd, uds_ftldlbd (after nacc_na()), recode_udsd(), ...

# Participant-level covariates ----

# APOE genotype (first non-missing), first UDS diagnosis, demographics
apoe <- uds_ftldlbd %>%
  arrange(NACCID, NACCVNUM) %>%
  filter(!is.na(NACCAPOE), NACCAPOE != 9) %>%
  distinct(NACCID, .keep_all = TRUE) %>%
  transmute(NACCID,
    APOE = case_when(
      NACCAPOE == 1 ~ 'e3e3',
      NACCAPOE == 2 ~ 'e3e4',
      NACCAPOE == 3 ~ 'e3e2',
      NACCAPOE == 4 ~ 'e4e4',
      NACCAPOE == 5 ~ 'e4e2',
      NACCAPOE == 6 ~ 'e2e2') %>%
      factor(levels = c('e2e2', 'e3e2', 'e4e2', 'e3e3', 'e3e4', 'e4e4')))

dx0 <- uds_ftldlbd %>%
  filter(!is.na(NACCUDSD)) %>%
  arrange(NACCID, VISITDATE) %>%
  distinct(NACCID, .keep_all = TRUE) %>%
  transmute(NACCID, Dx = recode_udsd(NACCUDSD) %>% fct_drop())

demog <- dd %>%
  filter(!is.na(BIRTHDATE)) %>%
  distinct(NACCID, BIRTHDATE, RACE, SEX, EDUC, HISPANIC) %>%
  distinct(NACCID, .keep_all = TRUE) %>%
  inner_join(dx0, by = "NACCID") %>%
  inner_join(apoe, by = "NACCID")

# Outcomes ----

# hippocampal atrophy: hippocampal volume adjusted for ICV, Z-scored and sign
# flipped so higher = more atrophy. The ICV adjustment is estimated
# separately for each MRI source (legacy mixed protocol: HIPPOVOL and
# NACCICV; SCAN/CLARiTI: FreeSurfer HIPPOCAMPUS and eTIV), in cognitively
# normal participants (UDS diagnosis at the scan), first scan per participant:
#   HIPPOCAMPUS ~ ICV + age.
# Each scan's adjusted volume is its residual from its source's
# cognitively normal expectation at its own ICV and age 70, so age trends
# are kept and source offsets are removed. A single slope pooled over all
# scans and diagnoses under-corrected for ICV (the steeper legacy slope in
# particular), leaving women with spuriously smaller adjusted volumes.
# ICV is each scan's own value (mri_hipp from the shared preparation), not
# the participant average in dd.
hipp_scans <- mri_hipp %>%
  filter(!is.na(HIPPOCAMPUS), !is.na(ICV)) %>%
  transmute(NACCID, DATE, HIPPOCAMPUS, ICV,
    source = if_else(PROJECT == "SCAN MP", "legacy", "SCAN")) %>%
  inner_join(dd %>% select(NACCID, DATE, NACCUDSD, Age), by = c("NACCID", "DATE")) %>%
  filter(!is.na(Age))
icv_ref <- hipp_scans %>%
  filter(recode_udsd(NACCUDSD) == "Normal cognition") %>%
  arrange(NACCID, source, DATE) %>%
  distinct(NACCID, source, .keep_all = TRUE)
icv_fits <- split(icv_ref, icv_ref$source) %>%
  lapply(function(d) lm(HIPPOCAMPUS ~ ICV + Age, data = d))
print(lapply(icv_fits, function(m) round(coef(summary(m)), 4)))
hipp_scans <- hipp_scans %>%
  group_by(source) %>%
  mutate(Hipp_res = HIPPOCAMPUS -
    predict(icv_fits[[first(source)]], newdata = pick(ICV) %>% mutate(Age = 70))) %>%
  ungroup() %>%
  mutate(Hipp_atrophy = scale(-Hipp_res)[, 1])

# cognition is sign flipped so higher = worse, like the imaging outcomes
outcomes <- bind_rows(
  hipp_scans %>%
    transmute(NACCID, DATE, Y = Hipp_atrophy,
      outcome = 1, Outcome = 'Hipp. atrophy (Z-score)'),
  dd %>% filter(!is.na(CENTILOIDS)) %>%
    transmute(NACCID, DATE, Y = CENTILOIDS,
      outcome = 2, Outcome = 'Amyloid PET (CL)'),
  dd %>% filter(!is.na(Tau_PET_FTP)) %>%
    transmute(NACCID, DATE, Y = Tau_PET_FTP,
      outcome = 3, Outcome = 'Tau PET (SUVR)'),
  dd %>% filter(!is.na(PHC_MEM)) %>%
    transmute(NACCID, DATE, Y = -PHC_MEM, outcome = 4, Outcome = 'Memory'),
  dd %>% filter(!is.na(PHC_EXF)) %>%
    transmute(NACCID, DATE, Y = -PHC_EXF, outcome = 5, Outcome = 'Exec Function'),
  dd %>% filter(!is.na(PHC_LAN)) %>%
    transmute(NACCID, DATE, Y = -PHC_LAN, outcome = 6, Outcome = 'Language'))

# Long data ----

ddl <- outcomes %>%
  filter(!is.na(Y), !is.na(DATE)) %>%
  inner_join(demog, by = "NACCID") %>%
  group_by(NACCID) %>%
  mutate(
    age = as.numeric(DATE - BIRTHDATE) / 365.25,
    age0 = min(age, na.rm = TRUE),
    years = age - age0) %>%
  ungroup()

complete_covariates <- ddl %>%
  select(NACCID, age0, SEX, APOE, EDUC) %>%
  filter(SEX %in% c('Female', 'Male')) %>%
  distinct() %>%
  na.omit()

ddl <- ddl %>%
  filter(NACCID %in% complete_covariates$NACCID) %>%
  mutate(
    id = factor(NACCID) %>% as.numeric(),
    across(where(is.factor), fct_drop)) %>%
  arrange(id, outcome) %>%
  mutate(years_c = years)  # consider time centering with years_c = years - mean(years)

saveRDS(ddl, 'clariti-long-data.RDS')

# ATN complete: amyloid, tau, hippocampal atrophy, and memory ----
ids_by_outcome <- split(ddl$NACCID, ddl$Outcome) %>% lapply(unique)
id.a <- ids_by_outcome[['Amyloid PET (CL)']]
id.t <- ids_by_outcome[['Tau PET (SUVR)']]
id.n <- ids_by_outcome[['Hipp. atrophy (Z-score)']]
id.c <- ids_by_outcome[['Memory']]

id.int <- Reduce(intersect, list(id.a, id.t, id.n, id.c))
ddl_atn_complete <- ddl %>%
  filter(NACCID %in% id.int) %>%
  mutate(id = factor(NACCID) %>% as.numeric())
saveRDS(ddl_atn_complete, 'clariti-long-atn-complete-data.RDS')

# ATN union: any of amyloid, tau, or hippocampal atrophy, and memory ----
id.union <- intersect(unique(c(id.a, id.t, id.n)), id.c)
ddl_atn_union <- ddl %>%
  filter(NACCID %in% id.union) %>%
  mutate(id = factor(NACCID) %>% as.numeric())
saveRDS(ddl_atn_union, 'clariti-long-atn-union-data.RDS')

message(sprintf(paste(
  "Saved: %s participants overall; ATN complete %s; ATN union %s",
  "(CLARiTI EDC participants in union: %s)"),
  n_distinct(ddl$NACCID), length(id.int), length(id.union),
  sum(id.union %in% clariti_edc$NACCID)))
