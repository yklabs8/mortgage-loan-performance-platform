package com.loandw.review.web;

import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.web.bind.annotation.GetMapping;

import com.loandw.review.repository.ReviewRepository;

/**
 * The monthly report page reads rpt_review_case_monthly in the review database.
 * The page updates when the review database imports a report batch and displays that batch's data cutoff.
 */
@Controller
public class ReportController {

    private final ReviewRepository repo;

    public ReportController(ReviewRepository repo) {
        this.repo = repo;
    }

    @GetMapping("/reports")
    public String report(Model model) {
        model.addAttribute("rows", repo.reviewReport());
        model.addAttribute("total", repo.reviewReportTotal());
        return "report";
    }
}
