# Posterior-class PPC for the flortaucipir-scale refit (LC_FITS=fits-ftp).
# Run from reports/latent-class/: LC_FITS=fits-ftp Rscript designs/ppc-ftp/run-ppc.R <design>
id <- commandArgs(TRUE)[1]; K <- 3
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
source(file.path("designs", "design-helpers.R"))
source(file.path("designs", "ppc-design.R"))
wide_qz <- add_membership_columns(wide_qz)
wide_qz <- add_uds_column(wide_qz, ddl_qz)
res <- design_ppc(readRDS(design_fit_path(id, K)), parse_design(id), K, class_from = "posterior")
dir.create(ppc_dir, showWarnings = FALSE, recursive = TRUE)
saveRDS(res, file.path(ppc_dir, paste0(id, "_K", K, "_postclass.RDS")))
message("done")
