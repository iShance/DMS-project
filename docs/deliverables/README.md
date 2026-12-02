# AgriPulse deliverables

Six documents, in order. Each is a Word file (editable) with a PDF of the same content. All numbers were
read from the live warehouse `AgriPulse` (.\SQLEXPRESS) and the repository on 2 December 2026.

| # | Deliverable | Files | Content |
|---|---|---|---|
| 1 | Lineage | `01_Lineage_Report.docx/.pdf`, `01_lineage_objects.csv`, `01_lineage_columns.csv` | object-, row- and column-level lineage from the publishers to the predictions; one crop-year (Kenya · Maize · 2009) traced to single lines of the raw files |
| 2 | Gold feature description | `02_Gold_Feature_Description.docx/.pdf`, `02_gold_feature_catalog.csv` | the label and every Gold column: definition, source, timing, statistics, separating power, importance, feature sets, preparation, leakage rules |
| 3 | Gold report: sources to Gold | `03_Gold_Report_Sources_to_Gold.docx/.pdf` | sources, layers, all joins with type, keys and cardinality, star schema relationships, business and cleansing rules, the 20 checks, the semantic layer (9 validated metrics, 5 views) |
| 4 | EDA | `04_EDA_Report.docx/.pdf` | data quality, label, distributions, statistical tests, correlation, crops, regions, countries, systemic shocks, climate and weather, trend and drift, consequences for modelling |
| 5 | ML / deep learning model | `05_ML_Model_Report.docx/.pdf` | protocol, 25 classical model x feature-set results, production model (Bagging), neural network comparison (`src/mining/deep_model.py`), explanations, deployment to SQL, model card |
| 6 | Paper draft | `06_Paper_Draft.docx/.pdf` | IEEE-style conference paper draft with 25 references; author fields in brackets |

Figures made for these documents are in `figures/`; the other figures are in `reports/figures/`.
