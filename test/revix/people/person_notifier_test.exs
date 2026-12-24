defmodule Revix.People.PersonNotifierTest do
  use Revix.DataCase, async: true

  import Swoosh.TestAssertions

  alias Revix.People.Person
  alias Revix.People.PersonNotifier
  alias Revix.Sites

  @url "https://example.com/people/signin/tok123"
  @endpoint "https://revix.test/"

  defp person(attrs \\ %{}) do
    struct(%Person{email: "person@example.com", confirmed_at: nil}, attrs)
  end

  defp confirmed_person, do: person(%{confirmed_at: ~U[2026-01-01 00:00:00Z]})

  describe "confirmation email (unconfirmed person)" do
    test "has a plain subject, text and full HTML body" do
      assert {:ok, email} = PersonNotifier.deliver_login_instructions(person(), @url)

      assert email.subject == "Confirm your account"

      assert email.text_body == """
             Welcome to Revix.

             Confirm your account and sign in:

             #{@url}

             If you didn't create an account, you can ignore this email.
             """

      assert email.html_body =~ ~s(<html lang="en">)
      assert email.html_body =~ "<title>Confirm your account</title>"
      assert email.html_body =~ "<p>Welcome to Revix.</p>"
      assert email.html_body =~ "<p>Confirm your account and sign in:</p>"
      assert email.html_body =~ ~s(<a href="#{@url}">Confirm your account</a>)
      assert email.html_body =~ "<br>#{@url}</p>"

      assert email.html_body =~
               "<p>If you didn&#39;t create an account, you can ignore this email.</p>"

      assert_email_sent(email)
    end
  end

  describe "sign-in email (confirmed person)" do
    test "has a plain subject, text and full HTML body" do
      assert {:ok, email} = PersonNotifier.deliver_login_instructions(confirmed_person(), @url)

      assert email.subject == "Your sign-in link"

      assert email.text_body == """
             Sign in to Revix:

             #{@url}

             If you didn't ask to sign in, you can ignore this email.
             """

      assert email.html_body =~ "<title>Your sign-in link</title>"
      assert email.html_body =~ "<p>Sign in to Revix:</p>"
      assert email.html_body =~ ~s(<a href="#{@url}">Sign in</a>)

      assert email.html_body =~
               "<p>If you didn&#39;t ask to sign in, you can ignore this email.</p>"
    end
  end

  describe "deliver_login_instructions/3 — sign-in code" do
    test "both emails offer the code in text and HTML" do
      for person <- [person(), confirmed_person()] do
        assert {:ok, email} =
                 PersonNotifier.deliver_login_instructions(person, @url, code: "042917")

        assert email.text_body =~ "#{@url}\n\nOr enter this code on the sign-in page: 042917\n\n"

        assert email.html_body =~
                 "<p>Or enter this code on the sign-in page: <strong>042917</strong></p>"
      end
    end

    test "leaves the code out when there is none" do
      {:ok, email} = PersonNotifier.deliver_login_instructions(confirmed_person(), @url)

      refute email.text_body =~ "Or enter this code"
      refute email.html_body =~ "Or enter this code"
      refute email.html_body =~ "<p></p>"
    end
  end

  describe "email-change email" do
    test "has a plain subject, text and full HTML body" do
      assert {:ok, email} = PersonNotifier.deliver_update_email_instructions(person(), @url)

      assert email.subject == "Confirm your new email address"

      assert email.text_body == """
             Confirm your new email address for Revix:

             #{@url}

             If you didn't ask to change your email, you can ignore this email.
             """

      assert email.html_body =~ "<p>Confirm your new email address for Revix:</p>"
      assert email.html_body =~ ~s(<a href="#{@url}">Confirm your new email address</a>)

      assert email.html_body =~
               "<p>If you didn&#39;t ask to change your email, you can ignore this email.</p>"
    end
  end

  describe "no bulk-mail markers" do
    test "bodies neither greet by address nor carry divider lines" do
      for {:ok, email} <- [
            PersonNotifier.deliver_login_instructions(person(), @url),
            PersonNotifier.deliver_login_instructions(confirmed_person(), @url),
            PersonNotifier.deliver_update_email_instructions(person(), @url)
          ] do
        refute email.text_body =~ "person@example.com"
        refute email.html_body =~ "person@example.com"
        refute email.text_body =~ "====="
      end
    end
  end

  describe "site branding" do
    test "with an endpoint and no site row: default title in subject and body" do
      assert {:ok, email} =
               PersonNotifier.deliver_login_instructions(confirmed_person(), @url,
                 endpoint: @endpoint
               )

      assert email.subject == "Revix — Your sign-in link"
      assert {"Revix", _addr} = email.from
    end

    test "with a configured site title: subject, From name and body use it" do
      {:ok, _site} = Sites.update_site(@endpoint, %{title: "Curt's Place"})

      assert {:ok, email} =
               PersonNotifier.deliver_update_email_instructions(person(), @url,
                 endpoint: @endpoint
               )

      assert email.subject == "Curt's Place — Confirm your new email address"
      assert {"Curt's Place", _addr} = email.from
      assert email.text_body =~ "for Curt's Place:"
      assert email.html_body =~ "for Curt&#39;s Place:</p>"
      assert email.html_body =~ "<title>Curt&#39;s Place — Confirm your new email address</title>"
    end

    test "subject is the same for every send, with no timestamp" do
      {:ok, a} = PersonNotifier.deliver_login_instructions(person(), @url)
      {:ok, b} = PersonNotifier.deliver_login_instructions(person(), @url)

      assert a.subject == b.subject
      refute a.subject =~ "UTC"
    end
  end

  describe "HTML escaping" do
    test "escapes metacharacters in the URL for the HTML body but not the text body" do
      url = "https://example.com/x?a=1&b=2"

      assert {:ok, email} = PersonNotifier.deliver_login_instructions(person(), url)

      assert email.html_body =~ ~s(<a href="https://example.com/x?a=1&amp;b=2">)
      assert email.html_body =~ "<br>https://example.com/x?a=1&amp;b=2</p>"
      refute email.html_body =~ "a=1&b=2"
      assert email.text_body =~ "\n#{url}\n"
    end
  end
end
