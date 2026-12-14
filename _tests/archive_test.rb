# frozen_string_literal: true

require "bundler/setup"
require "jekyll"
require "minitest/autorun"
require "nokogiri"
require "time"

class ArchiveTest < Minitest::Test
  INDEX_PATH = File.expand_path("../index.html", __dir__)

  def test_categories_and_identifier_order_ignore_publication_dates
    posts = [
      post("Newest project", "Project", "2026-12-14"),
      post("CVE-2025-10000", "Linux kernel", "2026-12-01", cve: "CVE-2025-10000"),
      post("Issue 99", "V8", "2026-12-14"),
      post("CVE-2024-100000", "Linux kernel", "2026-12-14", cve: "CVE-2024-100000"),
      post("Issue 100", "V8", "2026-12-01"),
      post("Older project", "Project", "2026-12-01"),
      post("CVE-2025-9999", "Linux kernel", "2026-12-07", cve: "CVE-2025-9999"),
      post("Issue 9", "V8", "2026-12-07"),
      post("CVE-2024-99999", "Linux kernel", "2026-12-09", cve: "CVE-2024-99999")
    ]

    archive = render_archive(posts)
    assert_equal ["V8", "Linux kernel", "Project"], archive.css("section h2").map(&:text)
    assert_equal ["Issue 100", "Issue 99", "Issue 9"], titles_in(archive, "v8")
    assert_equal ["CVE-2025-10000", "CVE-2025-9999", "CVE-2024-100000", "CVE-2024-99999"],
                 titles_in(archive, "linux-kernel")
    assert_equal ["Newest project", "Older project"], titles_in(archive, "project")
    assert_equal "2026-12-01", archive.at_css("#category-v8 + ul time").text
  end

  def test_target_is_optional_and_escaped
    archive = render_archive([
      post("Issue 9", "V8", "2026-12-07", target: "V8 <script>unsafe()</script> & TurboFan"),
      post("Issue 99", "V8", "2026-12-08")
    ])

    targets = archive.css(".archive-post-summary span.archive-post-target")
    assert_equal 1, targets.length
    assert_equal "<script>unsafe()</script> & TurboFan", targets.first.text
    assert_empty targets.first.element_children
    assert_equal ["Issue 99", "Issue 9"], titles_in(archive, "v8")
  end

  def test_only_v8_category_targets_lose_a_leading_v8_prefix
    posts = [
      post("Issue 99", "V8", "2026-12-07", target: "V8 TurboFan"),
      post("Issue 9", "V8", "2026-12-08", target: "TurboFan V8 integration"),
      post("A project", "Project", "2026-12-14", target: "V8 tooling")
    ]

    archive = render_archive(posts)
    assert_equal ["TurboFan", "TurboFan V8 integration"],
                 archive.css("#category-v8 + ul .archive-post-target").map(&:text)
    assert_equal "V8 tooling", archive.at_css("#category-project + ul .archive-post-target").text
    assert_equal "V8 TurboFan", posts.first["target"]
  end

  def test_empty_categories_are_omitted
    archive = render_archive([post("A project", "Project", "2026-12-14")])

    assert_equal ["Project"], archive.css("section h2").map(&:text)
    assert_empty archive.css(".archive-empty")
  end

  def test_empty_archive_has_an_empty_state
    archive = render_archive([])

    assert_empty archive.css("section")
    assert_equal "No posts yet.", archive.at_css(".archive-empty p").text
  end

  private

  def post(title, section, date, **metadata)
    {
      "title" => title,
      "section" => section,
      "date" => Time.iso8601("#{date}T00:00:00+09:00"),
      "url" => "/fixture/#{title.downcase.tr(' ', '-')}/"
    }.merge(metadata.transform_keys(&:to_s))
  end

  def render_archive(posts)
    source = File.read(INDEX_PATH).sub(/\A---\s*\n.*?\n---\s*\n/m, "")
    site = Struct.new(:config).new("baseurl" => "")
    html = Liquid::Template.parse(source).render!(
      { "site" => { "posts" => posts } },
      registers: { site: site },
      strict_variables: false,
      strict_filters: true
    )
    Nokogiri::HTML.fragment(html)
  end

  def titles_in(archive, category)
    archive.css("#category-#{category} + ul .archive-post-summary a").map(&:text)
  end
end
