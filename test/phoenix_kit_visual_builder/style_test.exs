defmodule PhoenixKitVisualBuilder.StyleTest do
  use ExUnit.Case, async: true

  alias PhoenixKitVisualBuilder.Style

  describe "validate/2" do
    test "accepts the values Grid and Flexbox need" do
      for value <- [
            "repeat(auto-fit, minmax(240px, 1fr))",
            "1fr 2fr",
            "calc(100% - 2rem)",
            "clamp(1rem, 2vw, 3rem)",
            "var(--vb-gap)",
            "span 2",
            "1 / -1",
            ~s("header header" "aside main")
          ] do
        assert {:ok, ^value} = Style.validate("grid-template-columns", value)
      end
    end

    test "refuses anything that could leave the declaration, add a rule or load a resource" do
      for value <- [
            "red !important",
            "red; color: blue",
            "red}body{color:red",
            "</style><script>alert(1)</script>",
            "@import url(x)",
            "url(https://example.com/x.png)",
            "URL(//evil.example/x)",
            ~s|image-set("https://example.com/p.png" 1x)|,
            "Image(x)",
            "element(#x)",
            "expression(alert(1))",
            "red /* x */",
            "red\\9",
            ~s(red"),
            "calc(1px",
            "1px)",
            "red\nblue;"
          ] do
        assert {:error, _} = Style.validate("background-image", value),
               "accepted #{inspect(value)}"
      end
    end

    test "refuses an unknown property" do
      assert {:error, "unknown property"} = Style.validate("behavior", "url(x.htc)")
      assert {:error, "unknown property"} = Style.validate("--x", "1")
    end

    test "a property edited with a fixed list takes only its keywords, a global keyword or a variable" do
      assert {:ok, "grid"} = Style.validate("display", "grid")
      assert {:ok, "inherit"} = Style.validate("display", "inherit")
      assert {:ok, "var(--vb-display)"} = Style.validate("display", "var(--vb-display)")
      assert {:error, _} = Style.validate("display", "gridd")
      assert {:error, _} = Style.validate("display", "var(--vb-x) grid")
    end

    test "collapses whitespace and caps length" do
      assert {:ok, "1fr 1fr"} = Style.validate("grid-template-columns", "  1fr \n\t 1fr ")
      assert {:error, "value is too long"} = Style.validate("width", String.duplicate("1", 401))
    end
  end

  describe "put/4 and drop/3" do
    test "an empty value removes the property, and an emptied breakpoint goes" do
      {:ok, styles} = Style.put(%{}, "mobile", "gap", "8px")
      assert styles == %{"mobile" => %{"gap" => "8px"}}
      assert {:ok, %{}} = Style.put(styles, "mobile", "gap", "")
      assert {:error, "unknown breakpoint"} = Style.put(%{}, "watch", "gap", "1px")
    end
  end

  describe "inheritance" do
    @styles %{"base" => %{"gap" => "24px", "display" => "grid"}, "tablet" => %{"gap" => "16px"}}

    test "effective/2 layers narrower breakpoints over wider ones" do
      assert Style.effective(@styles, "mobile") == %{"gap" => "16px", "display" => "grid"}
      assert Style.effective(@styles, "base") == %{"gap" => "24px", "display" => "grid"}
    end

    test "source/3 says where a value comes from" do
      assert Style.source(@styles, "tablet", "gap") == {:own, "16px"}
      assert Style.source(@styles, "mobile", "gap") == {:inherited, "tablet", "16px"}
      assert Style.source(@styles, "mobile", "display") == {:inherited, "base", "grid"}
      assert Style.source(@styles, "mobile", "color") == :unset
    end
  end

  describe "stylesheet/1" do
    test "base rules first, then tablet before mobile; shorthands before longhands" do
      css =
        Style.stylesheet([
          {".a",
           %{
             "base" => %{"margin-top" => "8px", "margin" => "0"},
             "mobile" => %{"gap" => "4px"},
             "tablet" => %{"gap" => "8px"}
           }}
        ])

      assert css ==
               ".a{margin:0;margin-top:8px}" <>
                 "@media (max-width:1024px){.a{gap:8px}}" <>
                 "@media (max-width:767px){.a{gap:4px}}"
    end
  end

  describe "clean/1 and clean_vars/1" do
    test "drop whatever put/4 would have refused" do
      dirty = %{
        "base" => %{"display" => "grid", "color" => "red;}", "behavior" => "x"},
        "watch" => %{"gap" => "1px"},
        "mobile" => "nope"
      }

      assert Style.clean(dirty) == %{"base" => %{"display" => "grid"}}
      assert Style.clean("nope") == %{}

      assert Style.clean_vars(%{"primary" => "#fff", "Bad Name" => "1", "x" => "url(a)"}) ==
               %{"primary" => "#fff"}
    end
  end
end
